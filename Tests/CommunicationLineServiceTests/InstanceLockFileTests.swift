import CommunicationLineService
import Foundation
import Testing

/// The lock file of a store is the service's own file; nothing else may stand in for it.
@Suite struct InstanceLockFileTests {
  private let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("il-\(UUID().uuidString.prefix(8))", isDirectory: true)

  @Test(arguments: ["a link", "a second name of another file", "a pipe"])
  func somethingElseAtTheLockPathIsRefused(planted: String) throws {
    let store = root.appendingPathComponent("s", isDirectory: true)
    try FileManager.default.createDirectory(
      at: store, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let other = root.appendingPathComponent("other").path
    #expect(FileManager.default.createFile(atPath: other, contents: Data()), "another file")
    #expect(chmod(other, 0o644) == 0, "with its own mode")
    let lock = store.appendingPathComponent(ServiceHost.lockName).path
    switch planted {
    case "a link": #expect(symlink(other, lock) == 0, "planted")
    case "a pipe": #expect(mkfifo(lock, 0o600) == 0, "planted")
    default: #expect(link(other, lock) == 0, "planted")
    }

    #expect(throws: ServiceHostError.self) { try ServiceHost.start(storeFolder: store).stop() }

    let mode = try FileManager.default.attributesOfItem(atPath: other)[.posixPermissions] as? Int
    #expect(mode == 0o644, "the other file is not touched")
  }
}
