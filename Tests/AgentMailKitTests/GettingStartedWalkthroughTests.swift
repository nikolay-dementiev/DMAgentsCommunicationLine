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

  /// The lines of the first shell block of the page that holds `marker`, minus the lines that start a
  /// program of this package (those are run as built programs) or a build.
  private func shellLines(containing marker: String, only prefixes: [String] = []) throws
    -> [String]
  {
    let path = Repository.root.appendingPathComponent("docs/getting-started.md")
    let text = try String(contentsOf: path, encoding: .utf8)
    let parts = text.components(separatedBy: "```")
    let blocks = stride(from: 1, to: parts.count, by: 2).compactMap {
      parts[$0].hasPrefix("\n") ? parts[$0] : nil
    }
    let block = try #require(blocks.first { $0.contains(marker) }, "a shell block has \(marker)")
    return block.split(separator: "\n").map(String.init).filter { line in
      !line.isEmpty
        && (prefixes.isEmpty ? true : prefixes.contains { line.hasPrefix($0) })
    }
  }

  /// Runs lines of the page with `/bin/sh` and the given home, as a reader would type them.
  private func typed(_ lines: [String], home: String) async throws {
    for line in lines {
      let ran = try await OffPool.run {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", line]
        process.environment = ["HOME": home, "PATH": "/usr/bin:/bin"]
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let (outData, errData) = Blocking.collect(process, out: out, err: err)
        return Ran(
          status: process.terminationStatus, stdout: String(decoding: outData, as: UTF8.self),
          stderr: String(decoding: errData, as: UTF8.self))
      }
      print("[page] \(line) -> \(ran.status)")
      #expect(ran.status == 0, "the line of the page works: \(line): \(ran.stderr)")
    }
  }

  /// Writes the settings file at the place the page names; the folder is the one a line of the page made.
  private func write(_ settings: String, home: String) throws {
    let path = "\(home)/.config/agent-mail/agents_settings.json"
    try settings.write(toFile: path, atomically: true, encoding: .utf8)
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

    try await typed(try shellLines(containing: "mkdir -m 700"), home: home)
    try write(try page(0).replacingOccurrences(of: "<home>", with: home), home: home)
    try await typed(
      try shellLines(containing: "sed -i", only: ["sed ", "chmod "]), home: home)
    try expectMailboxPrivate(home: home)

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
    try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    // Only the folder that a line of the page makes: the page's own `mkdir`, then the observer token
    // at the path the page names.
    try await typed(
      try shellLines(containing: "export STORE", only: ["mkdir "]), home: home)
    _ = try await service.issueObserverToken(to: "\(home)/.config/agent-mail/observer.token")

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
    try await typed(
      try shellLines(containing: "sed -i", only: ["sed ", "chmod "]), home: home)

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
