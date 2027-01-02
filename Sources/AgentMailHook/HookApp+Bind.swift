import AgentMailCommlineChannel
import AgentMailApplication
import Foundation

// MARK: - bind, unbind, check

extension HookApp {
  struct Refused: Error, CustomStringConvertible {
    let description: String
  }

  func check(_ arguments: HookArguments, complaints: Complaints) async -> Result {
    do {
      let config = try WakeConfigStore(path: arguments.config).load()
      let folder = try Self.realFolder(arguments["--folder"] ?? "")
      guard let binding = config?.binding(client: arguments.client, directory: folder) else {
        throw Refused(description: "\(folder) is not bound for \(arguments.client.rawValue)")
      }
      // Counted as `stop` counts: what one channel cannot give is named, not a refusal.
      let waiting = try await counted(binding, complaints: complaints)
      return Result(
        output: Data("\(binding.agent.name): \(waiting.keys.count) unhandled".utf8),
        complaints: waiting.degraded.map { "not counted: \($0)" }
          + [Self.ledgerNote(waiting)].compactMap { $0 })
    } catch {
      return Result(status: 1, complaints: [Self.short(error)])
    }
  }

  func bind(_ arguments: HookArguments, complaints: Complaints) async -> Result {
    do {
      let folder = try Self.realFolder(arguments["--folder"] ?? "")
      // By identity: a folder has more than one spelling on this system.
      for wide in ["/", home] where WakeConfig.identity(wide) == WakeConfig.identity(folder) {
        throw Refused(description: "\(folder) is too wide: bind the folder of one project")
      }
      let binding = WakeBinding(
        client: arguments.client, folder: folder, agent: try agent(of: arguments),
        agentEntry: arguments["--agent-entry"])
      // Refused before anything is asked or written.
      _ = try WakeConfig(agents: [binding]).encoded()
      _ = try await answering(binding, complaints: complaints)
      if case .commline = binding.agent { try await requireName(of: binding.agent) }
      try FileManager.default.createDirectory(
        atPath: (arguments.config as NSString).deletingLastPathComponent,
        withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      var there = false
      try WakeConfigStore(path: arguments.config).update { config in
        if let bound = config.binding(client: binding.client, directory: folder) {
          // The same entry again is done already; another one is never replaced unasked.
          guard bound.agent == binding.agent else {
            throw Refused(
              description:
                "\(folder) is bound already for \(binding.client.rawValue); unbind first")
          }
          there = true
          // The same agent takes on a program it is to be told of.
          if binding.agentEntry != nil {
            config.agents = config.agents.map { $0 == bound ? binding : $0 }
          }
          return
        }
        config.agents.append(binding)
      }
      let verb = there ? "already bound" : "bound"
      return Result(output: Data("\(verb) \(binding.agent.name) to \(folder)".utf8))
    } catch {
      return Result(status: 1, complaints: [Self.short(error)])
    }
  }

  func unbind(_ arguments: HookArguments) -> Result {
    let asked = arguments["--folder"] ?? ""
    do {
      // A folder that is gone can still be unbound by the path it was bound with.
      let folder: String
      do { folder = try Self.realFolder(asked) } catch { folder = asked }
      // With the agent named, only the entry that binds exactly that agent goes.
      let agentOptions = [
        "--as", "--settings-dir", "--state-dir", "--name", "--store", "--token-file", "--commline",
      ]
      // Any of them asks for an exact entry; an incomplete agent is refused, not widened.
      let named = agentOptions.contains { arguments[$0] != nil }
      let only = named ? try agent(of: arguments) : nil
      try WakeConfigStore(path: arguments.config).update { config in
        let before = config.agents.count
        config.agents.removeAll {
          $0.client == arguments.client && $0.folder == folder && (only == nil || $0.agent == only)
        }
        guard config.agents.count < before else {
          let what = only.map { " to \($0.name)" } ?? ""
          throw Refused(
            description: "\(folder) is not bound\(what) for \(arguments.client.rawValue)")
        }
      }
      return Result(output: Data("unbound \(folder)".utf8))
    } catch {
      return Result(status: 1, complaints: [Self.short(error)])
    }
  }

  private func agent(of arguments: HookArguments) throws -> WakeBinding.Agent {
    let commline = ["--name", "--store", "--token-file", "--commline"].map { arguments[$0] }
    if let name = arguments["--as"], commline.allSatisfy({ $0 == nil }) {
      return .facade(
        name: name, settingsDir: arguments["--settings-dir"], stateDir: arguments["--state-dir"])
    }
    guard arguments["--as"] == nil, arguments["--settings-dir"] == nil, let name = commline[0],
      let store = commline[1], let tokenFile = commline[2], let binary = commline[3]
    else {
      throw Refused(description: "give --as, or all of --name --store --token-file --commline")
    }
    try WakeConfig.check(name: name)
    return .commline(
      name: name, binary: binary, store: store, tokenFile: tokenFile,
      stateDir: arguments["--state-dir"]
        ?? "\(home)/.local/state/agent-mail/hook-commline/\(name)")
  }

  private func counted(
    _ binding: WakeBinding, complaints: Complaints
  ) async throws -> MailCounter.Waiting {
    switch await patientCounter(complaints).count(binding) {
    case .skipped(let reason):
      throw Refused(description: "the agent does not answer: \(reason)")
    case .waiting(let waiting): return waiting
    }
  }

  /// The mail of a binding, counted with every channel answering.
  private func answering(
    _ binding: WakeBinding, complaints: Complaints
  ) async throws -> MailCounter.Waiting {
    let waiting = try await counted(binding, complaints: complaints)
    guard waiting.degraded.isEmpty else {
      throw Refused(
        description: "the agent does not answer: \(waiting.degraded.joined(separator: "; "))")
    }
    return waiting
  }

  /// The token picks the mailbox, so the name that the wake text will use has to be its own.
  private func requireName(of agent: WakeBinding.Agent) async throws {
    guard case .commline(let name, let binary, let store, let tokenFile, _) = agent else { return }
    let result = try await CommlineBinaryGuard(inner: runner).run(
      ProcessSpec(
        executable: binary,
        arguments: ["--store", store, "--token-file", tokenFile, "--json", "whoami"],
        environment: ["HOME": home, "PATH": "/usr/bin:/bin", "LC_ALL": "C"]),
      timeout: personTimeout)
    guard result.status == 0 else { throw Refused(description: "commline whoami failed") }
    let answer = try JSONSerialization.jsonObject(with: result.stdout) as? [String: Any]
    guard let found = answer?["name"] as? String, found == name else {
      throw Refused(description: "the token file does not belong to \(name)")
    }
  }

  static func realFolder(_ path: String) throws -> String {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    var info = stat()
    guard realpath(path, &buffer) != nil, stat(path, &info) == 0,
      info.st_mode & S_IFMT == S_IFDIR
    else { throw Refused(description: "\(path) is not a folder") }
    return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
  }
}
