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

  public func isLoaded() throws -> Bool {
    try job.launchd.loadedJob(label: Self.label, userID: job.userID) != nil
  }

  public func load() throws {}

  public func unload() throws {}
}
