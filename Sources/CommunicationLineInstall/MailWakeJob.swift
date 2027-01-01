import Foundation

/// The LaunchAgent that keeps `mail-wake` running. Installing the program never loads it: the
/// person turns it on with `enable` and off with `disable`.
public struct MailWakeJob {
  public static let label = "com.commline.mail-wake"
  /// The command that turns the job on, as the install tells the person.
  public static let enableCommand = "commline mail-wake enable"

  private let job: LoginJob

  public init(home: URL, userID: UInt32, launchd: any LaunchdControl) {
    let layout = MailLayout(home: home)
    job = LoginJob(
      label: Self.label, home: layout.home,
      arguments: [layout.program("mail-wake").path, "run"], binFolder: layout.binFolder,
      userID: userID, launchd: launchd)
  }

  /// Writes the plist and loads the job.
  public func enable() throws -> [String] {
    try job.load()
    return [
      "mail-wake enabled", "plist: \(job.plistURL.path)", "program: \(job.program.path)",
      "check with: mail-wake status",
    ]
  }

  /// Unloads the job and removes its plist, when both are ours.
  public func disable() throws -> [String] {
    var lines: [String] = []
    if try job.stop() { lines.append("mail-wake stopped") }
    if try job.removePlistIfOurs() { lines.append("removed \(job.plistURL.path)") }
    return lines.isEmpty ? ["mail-wake was not enabled"] : lines
  }

  /// Whether this home has a plist of the job, so that uninstall knows `disable` is due.
  public var hasPlist: Bool { job.hasPlist }
}
