import Foundation

/// The LaunchAgent that keeps `mail-wake` running. Installing the program never loads it: the
/// person turns it on with `enable` and off with `disable`.
public struct MailWakeJob {
  public static let label = "com.commline.mail-wake"
  /// The command that turns the job on, as the install tells the person.
  public static let enableCommand = "commline mail-wake enable"

  let layout: MailLayout
  let userID: UInt32
  let launchd: any LaunchdControl

  public init(home: URL, userID: UInt32, launchd: any LaunchdControl) {
    layout = MailLayout(home: home)
    self.userID = userID
    self.launchd = launchd
  }

  var launchAgentsFolder: URL {
    layout.home.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
  }
  var plistURL: URL { launchAgentsFolder.appendingPathComponent(Self.label + ".plist") }
  var program: URL { layout.program("mail-wake") }

  /// A restart after every exit, so that a replaced program starts at once. No environment and no
  /// token: the program reads what it needs from the person's own files.
  func plistData() throws -> Data {
    let contents: [String: Any] = [
      "Label": Self.label,
      "ProgramArguments": [program.path, "run"],
      "RunAtLoad": true,
      "KeepAlive": true,
      "ThrottleInterval": 60,
    ]
    return try PropertyListSerialization.data(
      fromPropertyList: contents, format: .xml, options: 0)
  }

  // MARK: - Enable

  /// Writes the plist and loads the job. A job that is loaded and ours is replaced, so that a
  /// changed plist takes effect; one that is loaded and not ours is left alone.
  public func enable() throws -> [String] {
    guard userID != 0 else { throw InstallError.refusedAsRoot }
    try requireProgram()
    try requireLaunchAgentsFolder()
    try refuseLink(at: plistURL)
    _ = try requirePlistIsOursOrAbsent()
    let loaded = try launchd.loadedJob(label: Self.label, userID: userID)
    if let loaded, !isOurs(loaded) {
      throw InstallError.launchd(
        "\(Self.label) is loaded from \(loaded.plistPath) and runs \(loaded.programPath), not "
          + "this home's program; nothing was changed")
    }
    // The new plist is written before the old job is stopped: a failed write leaves the job as it was.
    do {
      try HostFiles.replace(try plistData(), at: plistURL, mode: 0o644)
    } catch {
      throw InstallError.filesystem(
        "\(plistURL.path) could not be written: \(error); the job was not changed")
    }
    if loaded != nil {
      do {
        try launchd.bootout(label: Self.label, userID: userID)
      } catch {
        throw InstallError.launchd(
          "\(error); the new plist was written and the old job still runs: run enable again")
      }
    }
    do {
      try launchd.bootstrap(plist: plistURL, userID: userID)
    } catch {
      throw InstallError.launchd(
        "\(error); the plist was written and no job is loaded now: run enable again")
    }
    return [
      "mail-wake enabled", "plist: \(plistURL.path)", "program: \(program.path)",
      "check with: mail-wake status",
    ]
  }

  // MARK: - Disable

  /// Unloads the job and removes its plist, when both are ours.
  public func disable() throws -> [String] {
    var lines: [String] = []
    if let job = try launchd.loadedJob(label: Self.label, userID: userID) {
      guard isOurs(job) else {
        throw InstallError.launchd(
          "\(Self.label) is loaded from \(job.plistPath), not from this home; nothing was changed")
      }
      try launchd.bootout(label: Self.label, userID: userID)
      lines.append("mail-wake stopped")
    }
    if try removePlistIfOurs() { lines.append("removed \(plistURL.path)") }
    return lines.isEmpty ? ["mail-wake was not enabled"] : lines
  }

  /// Whether this home has a plist of the job, so that uninstall knows `disable` is due.
  public var hasPlist: Bool {
    var info = stat()
    return lstat(plistURL.path, &info) == 0
  }

  /// Whether a plist is there, and refuses one that is not a regular file or does not name this
  /// job and this program: it is somebody else's and stays as it is.
  private func requirePlistIsOursOrAbsent() throws -> Bool {
    var info = stat()
    guard lstat(plistURL.path, &info) == 0 else { return false }
    guard info.st_mode & S_IFMT == S_IFREG else {
      throw InstallError.filesystem("\(plistURL.path) is not a regular file; it was left")
    }
    guard let data = try? Data(contentsOf: plistURL),
      let object = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any],
      object["Label"] as? String == Self.label,
      (object["ProgramArguments"] as? [String])?.first == program.path
    else {
      throw InstallError.filesystem("\(plistURL.path) is not this program's; it was left")
    }
    return true
  }

  private func removePlistIfOurs() throws -> Bool {
    guard try requirePlistIsOursOrAbsent() else { return false }
    guard unlink(plistURL.path) == 0 else {
      throw InstallError.filesystem("\(plistURL.path) could not be removed (errno \(errno))")
    }
    return true
  }

  // MARK: - Checks

  private func isOurs(_ job: LoadedJob) -> Bool {
    HomeService.isSameFile(job.plistPath, plistURL)
      && HomeService.isSameFile(job.programPath, program)
  }

  private func requireProgram() throws {
    do {
      try Self.requireTrusted(program.path, directory: false, caller: userID)
      try Self.requireTrusted(layout.binFolder.path, directory: true, caller: userID)
    } catch {
      throw InstallError.missingExecutable("\(error); run commline install first")
    }
    var info = stat()
    guard stat(program.path, &info) == 0, info.st_mode & 0o100 != 0 else {
      throw InstallError.missingExecutable(
        "\(program.path) is not executable; run commline install first")
    }
  }

  private func requireLaunchAgentsFolder() throws {
    var info = stat()
    if lstat(launchAgentsFolder.path, &info) != 0 {
      do {
        try FileManager.default.createDirectory(
          at: launchAgentsFolder, withIntermediateDirectories: true,
          attributes: [.posixPermissions: 0o755])
      } catch {
        throw InstallError.filesystem("\(launchAgentsFolder.path) could not be created: \(error)")
      }
    }
    do {
      try Self.requireTrusted(launchAgentsFolder.path, directory: true, caller: userID)
    } catch {
      throw InstallError.filesystem("\(error); nothing was changed")
    }
  }

  struct Untrusted: Error, CustomStringConvertible {
    let description: String
  }

  /// Not a link, of the right kind, owned by the caller and writable by nobody else.
  static func requireTrusted(_ path: String, directory: Bool, caller: UInt32) throws {
    var info = stat()
    guard lstat(path, &info) == 0 else {
      throw Untrusted(description: "\(path) cannot be inspected")
    }
    let kind = info.st_mode & S_IFMT
    guard kind == (directory ? S_IFDIR : S_IFREG) else {
      throw Untrusted(
        description: "\(path) is not a real \(directory ? "folder" : "file") (a link is refused)")
    }
    guard info.st_uid == caller else {
      throw Untrusted(description: "\(path) is not owned by the caller")
    }
    guard info.st_mode & 0o022 == 0 else {
      throw Untrusted(description: "\(path) is writable by group or others")
    }
  }

  private func refuseLink(at url: URL) throws {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { return }
    guard info.st_mode & S_IFMT == S_IFREG else {
      throw InstallError.filesystem("\(url.path) is not a regular file; nothing was changed")
    }
  }
}
