import Darwin
import Foundation

/// The loaded service belongs to another home, so this command may not stop it.
public struct OtherHomeService: Error, Equatable, CustomStringConvertible {
  public let job: LoadedJob
  public let home: String
  /// The service as `launchctl` names it, for the user who decides to stop it by hand.
  public let target: String

  public var description: String {
    "launchd runs a service of another home: plist \(job.plistPath), program \(job.programPath); "
      + "this home is \(home), so the service was not stopped. Run the command for the home that "
      + "service belongs to, or, if it may be stopped, run `launchctl bootout \(target)` and run "
      + "the command again"
  }
}

/// The service of the product as one home sees it. There is one label for the whole account, so the
/// loaded job is stopped only after launchd has said that it is the job of this home.
struct HomeService {
  let layout: HostLayout
  let userID: UInt32
  let launchd: any LaunchdControl

  /// Whether the service of this home is loaded.
  /// - Throws: `OtherHomeService` when another one is, and the error of launchd when it does not say.
  func isLoaded() throws -> Bool {
    let label = HostLayout.launchAgentLabel
    guard let job = try launchd.loadedJob(label: label, userID: userID) else { return false }
    guard Self.isSameFile(job.plistPath, layout.plistURL),
      Self.isSameFile(job.programPath, layout.serviceBinary)
    else {
      throw OtherHomeService(job: job, home: layout.home.path, target: "gui/\(userID)/\(label)")
    }
    return true
  }

  /// Stops the service of this home when it is loaded, and says whether it was.
  @discardableResult
  func unloadIfLoaded() throws -> Bool {
    guard try isLoaded() else { return false }
    try launchd.bootout(label: HostLayout.launchAgentLabel, userID: userID)
    return true
  }

  /// launchd may spell a path through a link that the home was not named with. A file that is gone
  /// cannot be resolved and is compared as written, so a doubt refuses.
  private static func isSameFile(_ reported: String, _ own: URL) -> Bool {
    resolved(reported) == resolved(own.path)
  }

  private static func resolved(_ path: String) -> String {
    guard let real = realpath(path, nil) else { return path }
    defer { free(real) }
    return String(cString: real)
  }
}
