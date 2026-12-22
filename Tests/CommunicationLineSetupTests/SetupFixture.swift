import CommunicationLineInstall
import Foundation

/// A throwaway home under the temporary folder. Nothing here reads the home of the account.
final class SetupFixture {
  let root: URL
  let launchd = FixedLaunchd()

  private let homeName: String

  /// `homeName` can hold what a shell would split or read.
  init(homeName: String = "fixture-home") throws {
    self.homeName = homeName
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("setup-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  }

  deinit { try? FileManager.default.removeItem(at: root) }

  var home: URL { root.appendingPathComponent(homeName, isDirectory: true) }
  var layout: HostLayout { HostLayout(home: home) }

  func write(_ text: String, to url: URL, mode: Int = 0o600) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
  }

  /// The files an install leaves behind, without running one.
  func installCommline() throws {
    try write(
      #"{"version":1,"files":[],"folders":[],"registrations":[],"storeFolder":""}"#,
      to: layout.manifestURL)
    try write("", to: layout.clientBinary, mode: 0o700)
    try write("not a real token", to: layout.ownerTokenURL)
  }

  func loadOwnService() {
    launchd.job = LoadedJob(
      plistPath: layout.plistURL.path, programPath: layout.serviceBinary.path)
  }
}

/// Answers the one question discovery asks, and records any call that would change the host.
final class FixedLaunchd: LaunchdControl, @unchecked Sendable {
  var job: LoadedJob?
  var failure: InstallError?
  private(set) var changes: [String] = []

  func loadedJob(label: String, userID: UInt32) throws -> LoadedJob? {
    if let failure { throw failure }
    return job
  }

  func bootstrap(plist: URL, userID: UInt32) throws { changes.append("bootstrap") }

  func bootout(label: String, userID: UInt32) throws { changes.append("bootout") }
}
