import CommunicationLineInstall
import Foundation

/// Reads what is already on the machine. It writes nothing and opens no token file.
public struct SetupDiscovery {
  private let layout: HostLayout
  private let userID: UInt32
  private let launchd: any LaunchdControl
  private let system: OperatingSystemVersion

  public init(
    home: URL, userID: UInt32, launchd: any LaunchdControl, system: OperatingSystemVersion
  ) {
    layout = HostLayout(home: home)
    self.userID = userID
    self.launchd = launchd
    self.system = system
  }

  public func run() -> DiscoveryReport {
    DiscoveryReport(
      platform: PlatformFinding(os: "", supported: false),
      commline: CommlineFinding(state: .unknown, binary: nil, store: nil, ownerTokenPresent: nil),
      unknown: [])
  }
}
