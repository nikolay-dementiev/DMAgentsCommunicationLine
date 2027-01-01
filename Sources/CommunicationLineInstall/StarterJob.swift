import Foundation

/// The LaunchAgent that keeps `commline-starter` running for the store of this home. Only
/// `autostart enable` loads it; switching the last agent off and `uninstall` end it.
public struct StarterJob {
  public static let label = "com.commline.starter"

  private let job: LoginJob
  private let patience: TimeInterval

  public init(
    home: URL, userID: UInt32, launchd: any LaunchdControl, patience: TimeInterval = 10
  ) {
    let layout = HostLayout(home: home)
    job = LoginJob(
      label: Self.label, home: home,
      arguments: [layout.starterBinary.path, "run", layout.storeFolder.path],
      binFolder: layout.binFolder, userID: userID, launchd: launchd)
    self.patience = patience
  }

  /// Whether this home ever loaded the job. A job of the same name without it is another home's.
  public var hasPlist: Bool { job.hasPlist }

  /// A job of the same name that is not this home's is not loaded as far as this home goes.
  public func isLoaded() throws -> Bool {
    guard let loaded = try job.launchd.loadedJob(label: Self.label, userID: job.userID) else {
      return false
    }
    return job.isOurs(loaded)
  }

  /// Writes the plist and loads the job.
  public func load() throws { try job.load() }

  /// Ends the job and waits until launchd no longer shows it, then removes the plist. A job that
  /// stays keeps its plist, so that a later run finds it.
  public func unload() throws {
    if try job.stop() {
      let deadline = Date().addingTimeInterval(patience)
      while try isLoaded() {
        guard Date() < deadline else {
          throw InstallError.launchd("\(Self.label) was told to end and is still loaded")
        }
        Thread.sleep(forTimeInterval: 0.05)
      }
    }
    _ = try job.removePlistIfOurs()
  }
}
