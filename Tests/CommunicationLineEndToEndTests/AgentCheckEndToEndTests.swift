import CommunicationLineInstall
import Foundation
import Testing

/// `commline agent check` through the real `commline` and `commline-service` processes, against a
/// throwaway home. The real home, the real instruction files and the real launchd are never touched.
struct AgentCheckEndToEndTests {
  private struct Setup {
    let world: EndToEndWorld
    let home: URL
    let instruction: String
    let command: String
    let token: String

    init() async throws {
      world = try await EndToEndWorld.make()
      home = URL(fileURLWithPath: "/tmp/clt-home-" + UUID().uuidString.prefix(8).lowercased())
      let layout = HostLayout(home: home)
      try FileManager.default.createDirectory(
        at: layout.supportFolder, withIntermediateDirectories: true)
      try Manifest(
        files: [layout.manifestURL.path], registrations: [], storeFolder: world.store.path
      )
      .write(to: layout.manifestURL)
      let added = try world.require(
        await world.asOwner([
          "agent", "add", "--family", "ops", "--role", "agent", "--name", "alice", "--client",
          "claude-code", "--home", home.path,
        ]), "agent add")
      func path(after label: String) throws -> String {
        let line = try #require(
          added.out.split(separator: "\n").first { $0.hasPrefix(label) }, "\(label) in \(added.out)"
        )
        return String(line.dropFirst(label.count))
      }
      instruction = try path(after: "instructions: ")
      command = try path(after: "command: ")
      token = try String(contentsOfFile: try path(after: "token file: "), encoding: .utf8)
        .trimmingCharacters(in: .newlines)
    }

    func check(_ extra: [String] = [], token: String? = nil) async throws
      -> (status: Int32, out: String, err: String)
    {
      try await world.run(
        ["agent", "check", "--client", "claude-code", "--home", home.path] + extra,
        token: token ?? self.token)
    }

    func remove() { try? FileManager.default.removeItem(at: home) }

    /// Bytes, mode and modification time of every file under the home and the store's agents.
    func fingerprint() throws -> [String: String] {
      var found: [String: String] = [:]
      for root in [home.path, world.store.path + "/agents"] {
        let walker = FileManager.default.enumerator(atPath: root)
        while let relative = walker?.nextObject() as? String {
          let path = root + "/" + relative
          var isFolder: ObjCBool = false
          FileManager.default.fileExists(atPath: path, isDirectory: &isFolder)
          if isFolder.boolValue { continue }
          let attributes = try FileManager.default.attributesOfItem(atPath: path)
          let stamp = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
          found[path] =
            "\(stamp) \(attributes[.posixPermissions] ?? 0) "
            + (try Data(contentsOf: URL(fileURLWithPath: path))).base64EncodedString()
        }
      }
      return found
    }
  }

  @Test func test_untouchedFiles_areSame_inTextAndInJSON() async throws {
    let setup = try await Setup()
    defer { setup.remove() }

    let text = try await setup.check()
    let json = try await setup.check(["--json"])

    #expect(text.status == 0, "every file is the same: \(text.err)")
    #expect(
      text.out == "instruction: same\n  \(setup.instruction)\ncommand: same\n  \(setup.command)",
      "the text: \(text.out)")
    #expect(text.err.isEmpty, "nothing on standard error")
    #expect(json.status == 0, "the document form exits 0 too: \(json.err)")
    let document = try #require(
      JSONSerialization.jsonObject(with: Data(json.out.utf8)) as? [String: Any], "one object")
    #expect(document["ok"] as? Bool == true, "ok")
    #expect(document["version"] as? Int == 1, "version")
    #expect(document["name"] as? String == "alice", "the name comes from the service")
  }

  @Test func test_aChangedFile_exits12_withTheReportOnStandardOutputOnly() async throws {
    let setup = try await Setup()
    defer { setup.remove() }
    let original = try String(contentsOfFile: setup.instruction, encoding: .utf8)
    var lines = original.components(separatedBy: "\n")
    lines[2] = "SECRET-LINE-0123456789"
    try lines.joined(separator: "\n").write(
      toFile: setup.instruction, atomically: false, encoding: .utf8)
    try FileManager.default.removeItem(atPath: setup.command)

    let text = try await setup.check()
    let json = try await setup.check(["--json"])

    #expect(text.status == 12, "files differ: \(text.err)")
    #expect(text.out.contains("instruction: differs"), "the instruction file differs: \(text.out)")
    #expect(text.out.contains("first difference at line 3"), "at line 3: \(text.out)")
    #expect(text.out.contains("command: missing"), "the command file is gone: \(text.out)")
    #expect(text.err.isEmpty && json.err.isEmpty, "an outcome writes nothing to standard error")
    #expect(
      !text.out.contains("SECRET") && !json.out.contains("SECRET"),
      "no content of a file is printed")
    #expect(json.status == 12, "the document form ends with 12 too")
    let document = try #require(
      JSONSerialization.jsonObject(with: Data(json.out.utf8)) as? [String: Any], "one object")
    #expect(document["ok"] as? Bool == false, "not ok")
  }

  @Test func test_checking_changesNothingOnDisk() async throws {
    let setup = try await Setup()
    defer { setup.remove() }
    try FileManager.default.removeItem(atPath: setup.command)
    let before = try setup.fingerprint()

    _ = try await setup.check()
    _ = try await setup.check(["--json"])

    #expect(try setup.fingerprint() == before, "files, modes and times are the same afterwards")
    #expect(before.count >= 3, "the manifest, the token and the instruction file were watched")
  }

  @Test func test_theOwnerAndTheObserver_areRefusedAsAgentRequired() async throws {
    let setup = try await Setup()
    defer { setup.remove() }
    let observer = try await setup.world.issuedAsOwner(["observer", "issue"])
    let owner = setup.world.ownerTokenValue

    for (kind, token) in [("owner", owner), ("observer", observer)] {
      let result = try await setup.check(token: token)

      #expect(result.status == 5, "\(kind): the permission class: \(result.err)")
      #expect(result.out.isEmpty, "\(kind): nothing on standard output")
      #expect(result.err.contains("agent_required"), "\(kind): the code is named: \(result.err)")
    }
  }

  @Test func test_anUnknownToken_isRefusedWithItsClass() async throws {
    let setup = try await Setup()
    defer { setup.remove() }

    let result = try await setup.check(token: "not-a-token-0123456789")

    #expect(result.status == 4, "the authentication class: \(result.err)")
    #expect(result.out.isEmpty, "nothing on standard output")
  }

  @Test func test_withoutAService_theStatusIsUnreachable() async throws {
    let setup = try await Setup()
    defer { setup.remove() }
    _ = await setup.world.stopService()

    let result = try await setup.check()

    #expect(result.status == 3, "nothing listens: \(result.err)")
    #expect(result.out.isEmpty, "nothing on standard output")
  }
}
