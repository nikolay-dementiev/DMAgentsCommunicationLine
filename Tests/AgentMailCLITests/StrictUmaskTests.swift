import Foundation
import Testing

/// What the programs create has the mode they mean, whatever the caller's umask takes away.
@Suite struct StrictUmaskTests {
  @Test(arguments: ["277", "400"])
  func theFacadeCreatesUsableFilesAndFolders(umask: String) async throws {
    let world = try await World()

    let body = world.folder.write("body.txt", "B")

    let sent = try await world.run(
      [
        "--as", "alice", "send", "--to", "bob", "--tag", "INFO", "--subject", "hi", "--body-file",
        body,
      ],
      umask: umask)
    let listed = try await world.run(["--as", "bob", "--json", "inbox"], umask: umask)
    let again = try await world.run(["--as", "bob", "--json", "inbox"], umask: umask)

    #expect(sent.status == 0, "sent: \(sent.stderr)")
    #expect(listed.status == 0, "listed: \(listed.stderr)")
    #expect(again.status == 0, "and again, over the files it made: \(again.stderr)")
    for root in [world.folder.file("state"), world.folder.file("box"), world.home + "/.local"] {
      let names = FileManager.default.enumerator(atPath: root)
      while let name = names?.nextObject() as? String {
        let path = "\(root)/\(name)"
        if name == "MAILBOX.md" { continue }
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        let folder = attributes[.type] as? FileAttributeType == .typeDirectory
        #expect(
          attributes[.posixPermissions] as? Int == (folder ? 0o700 : 0o600), "mode of \(path)")
      }
    }
  }
}
