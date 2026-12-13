import Darwin
import Foundation
import Testing

/// The store has to come out private whatever umask its creator has. The umask belongs to the
/// process, so these cases start the service as a child with its own umask instead of changing the
/// umask of the test process, where it would change the mode of every folder other tests create at
/// the same time.
@Suite struct StoreUmaskEndToEndTests {
  private static let serviceStartLimit: TimeInterval = 10

  /// `commline-service <folder>` started by a shell that has set `mask` first.
  private static func startService(under mask: mode_t, folder: String) throws -> Child {
    let service = try builtExecutable("commline-service")
    let octal = String(mask, radix: 8)
    return try Child(
      URL(fileURLWithPath: "/bin/sh"),
      ["-c", "umask \(octal); exec \"$0\" \"$@\"", service.path, folder])
  }

  private static func mode(of path: String) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: path)
    return try #require(attributes[.posixPermissions] as? Int)
  }

  @Test(arguments: [mode_t(0o022), mode_t(0o000), mode_t(0o077), mode_t(0o277)])
  func test_service_freshStore_isPrivateWhateverTheUmask(mask: mode_t) async throws {
    let scratch = ShortFolder()
    try FileManager.default.createDirectory(at: scratch.url, withIntermediateDirectories: true)
    let folder = scratch.path + "/store"
    let service = try Self.startService(under: mask, folder: folder)
    defer { service.terminate() }

    let socket = folder + "/commline.sock"
    let started = await offPool {
      let deadline = Date().addingTimeInterval(Self.serviceStartLimit)
      while !FileManager.default.fileExists(atPath: socket) && service.isRunning
        && Date() < deadline
      {
        pause(milliseconds: 20)
      }
      return FileManager.default.fileExists(atPath: socket)
    }
    try #require(started, "the service came up: \(service.standardError)")

    let database = folder + "/commline.sqlite"
    #expect(try Self.mode(of: folder) == 0o700, "folder is owner-only")
    #expect(try Self.mode(of: database) == 0o600, "database file is owner read and write only")
    #expect(
      try Self.mode(of: database + "-wal") == 0o600, "write-ahead log is owner read and write only")
    #expect(
      try Self.mode(of: database + "-shm") == 0o600,
      "shared-memory file is owner read and write only")
  }

  @Test(arguments: [mode_t(0o277), mode_t(0o177)])
  func test_service_manyStartingAtOnceOnAFreshFolder_noneFailsToOpenTheStore(
    mask: mode_t
  ) async throws {
    for round in 0..<5 {
      let scratch = ShortFolder()
      try FileManager.default.createDirectory(at: scratch.url, withIntermediateDirectories: true)
      let folder = scratch.path + "/store"
      let services = try (0..<8).map { _ in try Self.startService(under: mask, folder: folder) }
      defer { services.forEach { $0.terminate() } }

      // One of them wins the folder and keeps running; the others stop at the lock, after they
      // have opened the store. A refusal that names anything else, such as an unreadable lock file, is a failed start.
      let allButOneEnded = await offPool {
        let deadline = Date().addingTimeInterval(hangGuard)
        while services.filter(\.isRunning).count > 1, Date() < deadline { pause(milliseconds: 20) }
        return services.filter(\.isRunning).count <= 1
      }
      #expect(allButOneEnded, "round \(round): the services that lost the lock ended")
      let losers = try await sequentially(services) { service in
        service.isRunning ? nil : await service.waitForExit().map { _ in service.standardError }
      }
      for refusal in losers.compactMap({ $0 }) {
        #expect(
          refusal.contains("already running"),
          "round \(round): a service that did not win says another instance is running: \(refusal)"
        )
      }
      #expect(
        losers.compactMap({ $0 }).count < services.count,
        "round \(round): one service stays up and serves the folder")
    }
  }
}
