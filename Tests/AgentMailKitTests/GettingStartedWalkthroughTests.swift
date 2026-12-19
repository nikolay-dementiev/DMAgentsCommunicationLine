import AgentMailKit
import AgentMailTestSupport
import Foundation
import Testing

/// The page `docs/getting-started.md` walked from an empty home folder with the built programs. The two
/// settings files are the ones of the page, taken from it, with the paths of this machine filled in.
@Suite struct GettingStartedWalkthroughTests {
  private func page(_ index: Int) throws -> String {
    let path = Repository.root.appendingPathComponent("docs/getting-started.md")
    let text = try String(contentsOf: path, encoding: .utf8)
    let parts = text.components(separatedBy: "```")
    let blocks = stride(from: 1, to: parts.count, by: 2).compactMap {
      parts[$0].hasPrefix("json\n") ? String(parts[$0].dropFirst(5)) : nil
    }
    return try #require(blocks.dropFirst(index).first, "the page has settings block \(index)")
  }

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

  private func write(_ settings: String, home: String) throws {
    let folder = "\(home)/.config/agent-mail"
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    let path = "\(folder)/agents_settings.json"
    try settings.write(toFile: path, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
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
    try FileManager.default.createDirectory(
      atPath: "\(home)/agent-mail-demo", withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: "\(home)/agent-mail-demo/MAILBOX.md", contents: Data())
    try write(try page(0).replacingOccurrences(of: "<home>", with: home), home: home)

    let generated = try await run("mail-settings", ["generate"], home: home)
    print(
      "[file] mail-settings generate -> \(generated.status) \(generated.stdout) \(generated.stderr)"
    )
    #expect(generated.status == 0, "generate: \(generated.stdout) \(generated.stderr)")

    try await exchange(home: home, label: "file")
  }

  @Test func theCommlineWayFromAnEmptyHome() async throws {
    let folder = TemporaryFolder()
    let home = "\(folder.path)/home"
    let service = try await CommlineTestService.start()
    let alice = try await service.addAgent(family: "demo", name: "alice")
    let bob = try await service.addAgent(family: "demo", name: "bob")
    let observer = try await service.issueObserverToken()
    try FileManager.default.createDirectory(
      atPath: "\(home)/.config/agent-mail", withIntermediateDirectories: true)
    try FileManager.default.copyItem(
      atPath: observer, toPath: "\(home)/.config/agent-mail/observer.token")
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600], ofItemAtPath: "\(home)/.config/agent-mail/observer.token")

    // The page writes the places of an installed `commline`; this walk has the test copy instead.
    var settings = try page(1).replacingOccurrences(
      of: "<home>/Library/Application Support/commline/bin/commline", with: service.commlineBinary
    )
    .replacingOccurrences(
      of: "<home>/Library/Application Support/commline/store", with: service.store)
    for (name, value) in [
      ("<home>", home), ("<alice-id>", alice.principalID), ("<bob-id>", bob.principalID),
      ("<alice-token>", alice.tokenFile), ("<bob-token>", bob.tokenFile),
    ] {
      settings = settings.replacingOccurrences(of: name, with: value)
    }
    try write(settings, home: home)

    let generated = try await run("mail-settings", ["generate"], home: home)
    print(
      "[commline] mail-settings generate -> \(generated.status) \(generated.stdout) \(generated.stderr)"
    )
    #expect(generated.status == 0, "generate: \(generated.stdout) \(generated.stderr)")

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
