import CommunicationLineCLI
import CommunicationLineInstall
import CommunicationLineWire
import Foundation
import Testing

private final class Screen: @unchecked Sendable {
  var text = ""
}

/// The words `setup apply` gave to the mail tool, which a test runs itself.
final class MailToolWords: @unchecked Sendable {
  var words: [String] = []
}

/// The installed programs in a fixture home, `setup` run against their service, and the built
/// `mail-hook` doing what the written entries say.
struct HookedWorld {
  let installed: InstalledWorld
  let token: String
  let mailTool = MailToolWords()
  /// With `instructions`, each hooked agent has an instruction file and `codex` reads `claude`.
  var instructions = false
  var layout: HostLayout { installed.layout }
  var home: URL { layout.home }

  static let agents = [
    ("claude", "claude-code"), ("codex", "codex"), ("copilot", "copilot-cli"), ("writer", ""),
  ]

  init() async throws {
    installed = try InstalledWorld(subfolder: "fixture-home")
    _ = try await installed.install()
    token = try String(contentsOf: installed.layout.ownerTokenURL, encoding: .utf8)
      .trimmingCharacters(in: .newlines)
  }

  func folder(_ name: String) -> URL { home.appendingPathComponent("work/\(name)") }

  func run(_ arguments: [String]) throws -> (status: Int32, errors: String) {
    var errors = ""
    let screen = Screen()
    let connect: @Sendable (String) -> any ServiceConnection = {
      SocketServiceConnection(socketPath: $0)
    }
    let host = SystemHostCommands(
      executableFolder: try builtExecutable("commline").deletingLastPathComponent(), userID: 501,
      defaultHome: home, launchd: installed.launchd, connect: connect, hasTerminal: { true },
      askPerson: {
        screen.text += $0
        return "y"
      },
      // The mail tool is not this test's subject; `mail-hook` is run for real.
      runTool: { [mailTool] program, words, _ in
        if program.hasSuffix("/mail-settings") { mailTool.words = words }
        guard program.hasSuffix("/mail-hook") else { return 0 }
        let child = try Child(URL(fileURLWithPath: program), words)
        let status = child.waitForExit() ?? -1
        if status != 0 { Issue.record("mail-hook answered \(status): \(child.standardError)") }
        return status
      })
    let status = CommandRunner(
      connect: connect, tokenReader: TokenReader(standardInput: { nil }),
      standardOutput: { _ in }, standardError: { errors += $0 + "\n" }, host: host
    ).run(arguments)
    return (status, errors)
  }

  var planPath: String { home.appendingPathComponent("plan.json").path }

  func planApplyAndLink() throws {
    var entries: [String] = []
    for (name, client) in Self.agents {
      try FileManager.default.createDirectory(at: folder(name), withIntermediateDirectories: true)
      var hook = client.isEmpty ? "" : #","hook":true"#
      if instructions, !client.isEmpty {
        hook += #","instruction_file":""# + folder(name).path + #"/CLAUDE.local.md""#
      }
      entries.append(
        #"{"name":""# + name + #"","client":""# + (client.isEmpty ? "claude-code" : client)
          + #"","folder":""# + folder(name).path + #"""# + hook + "}")
    }
    let answers =
      #"{"version":1,"channel":"commline","groups":[{"name":"demo","agents":["#
      + entries.joined(separator: ",") + "]}]"
      + (instructions ? #","reads":[{"reader":"codex","agent":"claude"}]}"# : "}")
    try Data(answers.utf8).write(to: home.appendingPathComponent("answers.json"))
    for words in [
      [
        "setup", "plan", "--answers", home.appendingPathComponent("answers.json").path, "--out",
        planPath, "--token-file", layout.ownerTokenURL.path,
      ],
      ["setup", "apply", "--plan", planPath], ["setup", "link", "--plan", planPath],
    ] {
      let (status, errors) = try run(words)
      try #require(status == 0, "\(words[1]): \(errors)")
    }
  }

  func principals() throws -> [String: String] {
    let response = try SocketServiceConnection(socketPath: layout.socketURL.path).exchange(
      WireRequest(token: token, operation: "principal.list", arguments: [:]))
    guard case .object(let fields)? = response.result,
      case .array(let items)? = fields["principals"]
    else { throw ProcessError.didNotStart("principal.list answered: \(response)") }
    var found: [String: String] = [:]
    for case .object(let item) in items {
      if case .string(let name)? = item["name"], case .string(let id)? = item["id"] {
        found[name] = id
      }
    }
    return found
  }

  /// `writer` sends one message to each hooked agent.
  func sendMail() throws {
    let ids = try principals()
    let writer = try #require(ids["writer"], "the sender")
    for (name, client) in Self.agents where !client.isEmpty {
      let child = try Child(
        layout.clientBinary,
        [
          "--store", layout.storeFolder.path, "--token-file",
          layout.storeFolder.appendingPathComponent("agents/\(writer).token").path, "send", "--to",
          try #require(ids[name], "a recipient"), "--subject", "s", "--body", "b",
        ])
      try #require(child.waitForExit() == 0, "sent: \(child.standardError)")
    }
  }

  private func firstEntry(_ file: String, _ event: String) throws -> [String: Any] {
    let data = try Data(contentsOf: home.appendingPathComponent(file))
    let document = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    let list = (document?["hooks"] as? [String: Any])?[event] as? [[String: Any]]
    return try #require(list?.first, "an entry for \(event) in \(file)")
  }

  /// The Stop entry of each client, as that client would start it, read before anything is undone.
  func stopCalls() throws -> [(name: String, program: URL, words: [String], input: String)] {
    let claude = try #require(
      (try firstEntry(".claude/settings.json", "Stop")["hooks"] as? [[String: Any]])?.first)
    let codex = try #require(
      (try firstEntry(".codex/hooks.json", "Stop")["hooks"] as? [[String: Any]])?.first)
    let copilot = try firstEntry(".copilot/hooks/agent-mail.json", "agentStop")
    let shell = URL(fileURLWithPath: "/bin/sh")
    let ending = { (name: String) in
      #""cwd":""# + folder(name).path + #"","stop_hook_active":false}"#
    }
    return [
      (
        "claude", URL(fileURLWithPath: try #require(claude["command"] as? String)),
        try #require(claude["args"] as? [String]),
        #"{"hook_event_name":"Stop","session_id":"s1","transcript_path":"/t","#
          + ending("claude")
      ),
      (
        "codex", shell, ["-c", try #require(codex["command"] as? String)],
        #"{"hook_event_name":"Stop","session_id":"s2","# + ending("codex")
      ),
      (
        "copilot", shell, ["-c", try #require(copilot["bash"] as? String)],
        #"{"sessionId":"s3","# + ending("copilot")
      ),
    ]
  }
}

extension HookedWorld {
  private var program: URL {
    home.appendingPathComponent("Library/Application Support/agent-mail/bin/mail-hook")
  }

  /// Runs each entry as its client does, with a recorder where the program is, so that the words
  /// of the entry are seen as the program would get them.
  fileprivate func words(
    of calls: [(name: String, program: URL, words: [String], input: String)]
  ) throws -> [[String]] {
    let aside = program.appendingPathExtension("real")
    let record = home.appendingPathComponent("handed-words")
    try FileManager.default.moveItem(at: program, to: aside)
    defer {
      do {
        try FileManager.default.removeItem(at: program)
        try FileManager.default.moveItem(at: aside, to: program)
      } catch {
        Issue.record("the program could not be put back: \(error)")
      }
    }
    let recorder = "#!/bin/sh\nprintf '%s\\n' \"$@\" > '\(record.path)'\n"
    try Data(recorder.utf8).write(to: program)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: program.path)
    return try calls.map { call in
      let child = try Child(call.program, call.words, input: call.input)
      try #require(child.waitForExit() == 0, "\(call.name): \(child.standardError)")
      return try String(contentsOf: record, encoding: .utf8).split(separator: "\n").map(String.init)
    }
  }

  /// What the binding of one hooked agent reaches, counted as its `stop` counts. `check` is typed
  /// by a person and has no hook deadline, which load alone could use up.
  fileprivate func check(_ name: String, client: String, config: String) throws -> (
    status: Int32, out: String
  ) {
    let child = try Child(
      program,
      ["check", "--config", config, "--client", client, "--folder", folder(name).path])
    return (child.waitForExit() ?? -1, child.standardOutput)
  }
}

struct HookEndToEndTests {
  @Test func test_theWrittenEntriesReachTheMail_andSilentAfterUndo() async throws {
    let world = try await HookedWorld()

    try await offPool {
      try world.planApplyAndLink()
      try world.sendMail()
      let calls = try world.stopCalls()
      let config = world.home.appendingPathComponent(".config/agent-mail/wake.json").path
      let clients = Dictionary(uniqueKeysWithValues: HookedWorld.agents.map { ($0.0, $0.1) })

      for call in calls {
        // The program as installed takes the words of the entry, within its deadline or cut by it.
        let child = try Child(call.program, call.words, input: call.input)
        #expect(child.waitForExit() == 0, "\(call.name): \(child.standardError)")
      }
      for (call, words) in zip(calls, try world.words(of: calls)) {
        let client = try #require(clients[call.name], "a hooked agent")
        #expect(words == ["stop", "--client", client, "--config", config], "\(call.name)")
        let told = try world.check(call.name, client: client, config: config)
        #expect(told.out == "\(call.name): 1 unhandled\n", "\(call.name): \(told)")
      }

      let (status, errors) = try world.run(["setup", "undo", "--plan", world.planPath])
      #expect(status == 0, "undone: \(status) \(errors)")

      for call in calls {
        // The programs stay after undo; the binding is what is gone.
        let child = try Child(call.program, call.words, input: call.input)
        #expect(child.waitForExit() == 0, "\(call.name): \(child.standardError)")
        #expect(child.standardOutput.isEmpty, "\(call.name): \(child.standardOutput)")
        let client = try #require(clients[call.name], "a hooked agent")
        let gone = try world.check(call.name, client: client, config: config)
        #expect(gone.status == 1, "\(call.name) is bound no more: \(gone)")
      }
    }
  }
}
