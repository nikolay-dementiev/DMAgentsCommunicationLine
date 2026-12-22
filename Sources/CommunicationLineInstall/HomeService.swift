import Darwin
import Foundation

/// The loaded service belongs to another home, so this command may not stop it.
public struct OtherHomeService: Error, Equatable, CustomStringConvertible {
  public let job: LoadedJob
  public let home: String
  /// The domain of the account as `launchctl` names it, for the user who decides to act by hand.
  public let domain: String

  /// The message does not suggest running the command for the other home: that would change or
  /// remove the other installation.
  public var description: String {
    "launchd runs a service of another home: plist \(job.plistPath), program \(job.programPath); "
      + "this home is \(home), so the service was not stopped. If it may be stopped, run "
      + "`launchctl bootout \(domain)/\(HostLayout.launchAgentLabel)` and run the command again; "
      + "that service stays stopped until you load it again with "
      + "`launchctl bootstrap \(domain) \(Self.shellQuoted(job.plistPath))`"
  }

  /// The path is printed inside a command the user may paste into a shell.
  private static func shellQuoted(_ path: String) -> String {
    "'" + path.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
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
    guard layout.isOwnService(job) else {
      throw OtherHomeService(job: job, home: layout.home.path, domain: "gui/\(userID)")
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

  /// launchd, or a plist, may spell a path through a link that the home was not named with. A file
  /// that is gone cannot be resolved and is compared as written, so a doubt refuses.
  static func isSameFile(_ reported: String, _ own: URL) -> Bool {
    resolved(reported) == resolved(own.path)
  }

  private static func resolved(_ path: String) -> String {
    guard let real = realpath(path, nil) else { return path }
    defer { free(real) }
    return String(cString: real)
  }
}

extension HostLayout {
  /// Whether the loaded job is the service of this home. Install and discovery ask it here, so
  /// that they cannot judge one job differently.
  public func isOwnService(_ job: LoadedJob) -> Bool {
    HomeService.isSameFile(job.plistPath, plistURL)
      && HomeService.isSameFile(job.programPath, serviceBinary)
  }
}
