import AgentMailKit
import AgentMailTestSupport
import Foundation
import Testing

/// The page `docs/getting-started.md` walked from an empty home folder with the built programs. The two
/// settings files are the ones of the page, taken from it, with the paths of this machine filled in.
@Suite struct GettingStartedWalkthroughTests {
  /// Runs a built program with `input` on its standard input, as the page's `printf` pipe does.
  private func run(_ name: String, _ arguments: [String], input: String = "", home: String)
    async throws -> Ran
  {
    let environment = ["HOME": home, "PATH": "/usr/bin:/bin", "LC_ALL": "C"]
    return try await OffPool.run {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: try Binaries.path(name))
      process.arguments =
        (name == "agent-mail" ? patientChannels : []) + arguments
        + (name == "agent-mail" ? [] : patientChannels)
      process.environment = environment
      let out = Pipe()
      let err = Pipe()
      let stdin = Pipe()
      process.standardOutput = out
      process.standardError = err
      process.standardInput = stdin
      try process.run()
      stdin.fileHandleForWriting.write(Data(input.utf8))
      try stdin.fileHandleForWriting.close()
      let (outData, errData) = Blocking.collect(process, out: out, err: err)
      return Ran(
        status: process.terminationStatus, stdout: String(decoding: outData, as: UTF8.self),
        stderr: String(decoding: errData, as: UTF8.self))
    }
  }

  /// The shell lines of the section of the page under `heading`, with line continuations joined.
  private func lines(under heading: String) throws -> [String] {
    let path = Repository.root.appendingPathComponent("docs/getting-started.md")
    let text = try String(contentsOf: path, encoding: .utf8)
    let section = try #require(
      text.components(separatedBy: "\n## ").first { $0.hasPrefix(heading) }, "section \(heading)")
    let parts = section.components(separatedBy: "```")
    return stride(from: 1, to: parts.count, by: 2)
      .map { parts[$0].replacingOccurrences(of: "\\\n", with: " ") }
      .flatMap { $0.split(separator: "\n").map(String.init) }
  }

  /// The words of a line of the page, as a shell would give them to the program.
  private func words(_ line: String, home: String, values: [String: String]) -> [String] {
    var text = line
    for (name, value) in values { text = text.replacingOccurrences(of: name, with: value) }
    var words: [String] = []
    var word = ""
    var quoted = false
    for character in text {
      if character == "'" || character == "\"" {
        quoted.toggle()
      } else if character == " " && !quoted {
        if !word.isEmpty { words.append(word) }
        word = ""
      } else {
        word.append(character)
      }
    }
    if !word.isEmpty { words.append(word) }
    return words.map { $0.hasPrefix("~/") ? home + $0.dropFirst() : $0 }
  }

  /// Runs `mail-settings init` and the `add-agent` lines of a section on a terminal, answering yes.
  private func setUp(
    under heading: String, home: String, values: [String: String] = [:], extra: [String] = []
  ) async throws {
    let commands = try lines(under: heading).filter {
      $0 == "mail-settings init" || $0.hasPrefix("mail-settings add-agent ")
    }
    #expect(commands.count == 3, "init and two agents: \(commands)")
    for command in commands {
      let arguments = Array(words(command, home: home, values: values).dropFirst())
      let adds = arguments.first == "add-agent"
      let terminal = try TerminalRun(
        "mail-settings", arguments + (adds ? extra + patientChannels : []),
        environment: ["HOME": home, "PATH": "/usr/bin:/bin", "LC_ALL": "C"])
      if adds {
        let asked = await terminal.waitFor("[y/N]")
        #expect(asked, "it asks: \(terminal.printed)")
        terminal.send("y\n")
      }
      let result = await terminal.finish()
      #expect(result.status == 0, "the line of the page works: \(command): \(result.printed)")
    }
  }

  /// Nobody but the owner reaches the mailbox: the file and the folder that holds it.
  private func expectMailboxPrivate(home: String) throws {
    for path in ["\(home)/agent-mail-demo", "\(home)/agent-mail-demo/MAILBOX.md"] {
      let mode = try #require(
        try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int,
        "\(path) has a mode")
      #expect(mode & 0o077 == 0, "\(path) is closed to others, mode \(String(mode, radix: 8))")
    }
  }

  /// The four commands of the page that carry one message.
  private func exchange(home: String, label: String) async throws {
    let sent = try await run(
      "agent-mail",
      [
        "--as", "alice", "--json", "send", "--to", "bob", "--tag", "INFO", "--subject",
        "First message",
        "--body-file", "-",
      ], input: "Hello Bob", home: home)
    print(
      "[\(label)] send -> \(sent.status) \(sent.stdout.trimmingCharacters(in: .whitespacesAndNewlines))"
    )
    #expect(sent.status == 0, "alice sends: \(sent.stdout) \(sent.stderr)")

    let listed = try await run("agent-mail", ["--as", "bob", "--json", "inbox"], home: home)
    print(
      "[\(label)] inbox -> \(listed.status) \(listed.stdout.trimmingCharacters(in: .whitespacesAndNewlines))"
    )
    #expect(listed.status == 0, "bob lists: \(listed.stdout) \(listed.stderr)")
    let document = try #require(
      try JSONSerialization.jsonObject(with: Data(listed.stdout.utf8)) as? [String: Any],
      "inbox is JSON: \(listed.stdout)")
    let items = try #require(
      document["items"] as? [[String: Any]], "inbox has items: \(listed.stdout)")
    let key = try #require(
      items.first?["key"] as? String, "the first item has a key: \(listed.stdout)")

    let read = try await run("agent-mail", ["--as", "bob", "read", key], home: home)
    print(
      "[\(label)] read -> \(read.status) \(read.stdout.trimmingCharacters(in: .whitespacesAndNewlines))"
    )
    #expect(
      read.status == 0 && read.stdout.contains("Hello Bob"),
      "bob reads it: \(read.stdout) \(read.stderr)")

    let acknowledged = try await run("agent-mail", ["--as", "bob", "ack", key], home: home)
    print("[\(label)] ack -> \(acknowledged.status)")
    #expect(
      acknowledged.status == 0, "bob acknowledges: \(acknowledged.stdout) \(acknowledged.stderr)")

    let after = try await run("agent-mail", ["--as", "bob", "--json", "inbox"], home: home)
    let rest = (try? JSONSerialization.jsonObject(with: Data(after.stdout.utf8))) as? [String: Any]
    #expect((rest?["items"] as? [Any])?.isEmpty == true, "nothing waits any more: \(after.stdout)")
  }

  @Test func theFileWayFromAnEmptyHome() async throws {
    let folder = TemporaryFolder()
    let home = "\(folder.path)/home"
    try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    // A home folder that lets others in, as it is on many Macs.
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home)

    try await setUp(under: "Way 1", home: home)
    try expectMailboxPrivate(home: home)

    try await exchange(home: home, label: "file")
  }

  @Test func theCommlineWayFromAnEmptyHome() async throws {
    let folder = TemporaryFolder()
    let home = "\(folder.path)/home"
    let service = try await CommlineTestService.start()
    let alice = try await service.addAgent(family: "demo", name: "alice")
    let bob = try await service.addAgent(family: "demo", name: "bob")
    try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    // The page runs `init` first, which makes the folder the observer token goes into.
    try FileManager.default.createDirectory(
      atPath: "\(home)/.config/agent-mail", withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    _ = try await service.issueObserverToken(to: "\(home)/.config/agent-mail/observer.token")

    // The page relies on the places of an installed `commline`; this walk names the test copy.
    try await setUp(
      under: "Way 2", home: home,
      values: [
        "<alice-id>": alice.principalID, "<bob-id>": bob.principalID,
        "<alice-token>": alice.tokenFile, "<bob-token>": bob.tokenFile,
      ], extra: ["--binary", service.commlineBinary, "--store", service.store])

    try await exchange(home: home, label: "commline")
    await service.stop()
  }
}

private enum Repository {
  static let root: URL = {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<3 { url.deleteLastPathComponent() }
    return url
  }()
}
