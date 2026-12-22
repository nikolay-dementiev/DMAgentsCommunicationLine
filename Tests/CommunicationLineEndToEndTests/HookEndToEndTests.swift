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
      runTool: { [mailTool] program, words in
        if program.hasSuffix("/mail-settings") { mailTool.words = words }
        guard program.hasSuffix("/mail-hook") else { return 0 }
        let child = try Child(URL(fileURLWithPath: program), words)
        return child.waitForExit() ?? -1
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

struct HookEndToEndTests {
  @Test func test_theWrittenEntriesAreAnsweredByTheProgram_andSilentAfterUndo() async throws {
    let world = try await HookedWorld()

    try await offPool {
      try world.planApplyAndLink()
      try world.sendMail()
      let calls = try world.stopCalls()

      for call in calls {
        let child = try Child(call.program, call.words, input: call.input)
        #expect(child.waitForExit() == 0, "\(call.name): \(child.standardError)")
        #expect(
          child.standardOutput.contains(#""decision":"block""#),
          "\(call.name) is told of its mail: \(child.standardOutput)\(child.standardError)")
      }

      let (status, errors) = try world.run(["setup", "undo", "--plan", world.planPath])
      #expect(status == 0, "undone: \(status) \(errors)")

      for call in calls {
        // The programs stay after undo; the binding is what is gone.
        let child = try Child(call.program, call.words, input: call.input)
        #expect(child.waitForExit() == 0, "\(call.name): \(child.standardError)")
        #expect(child.standardOutput.isEmpty, "\(call.name): \(child.standardOutput)")
      }
    }
  }
}
