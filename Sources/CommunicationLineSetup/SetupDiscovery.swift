import CommunicationLineInstall
import Foundation

/// Reads what is already on the machine. It writes nothing and opens no token file.
public struct SetupDiscovery {
  private let layout: HostLayout
  private let userID: UInt32
  private let launchd: any LaunchdControl
  private let system: OperatingSystemVersion
  private let files: any FileProbe
  private let walkLimit: Int
  private let environment: [String: String]

  public init(
    home: URL, userID: UInt32, launchd: any LaunchdControl, system: OperatingSystemVersion,
    environment: [String: String] = [:], files: any FileProbe = DiskFileProbe(),
    walkLimit: Int = 10_000
  ) {
    self.environment = environment
    self.walkLimit = walkLimit
    layout = HostLayout(home: home)
    self.userID = userID
    self.launchd = launchd
    self.system = system
    self.files = files
  }

  public func run(_ request: DiscoveryRequest = DiscoveryRequest()) -> DiscoveryReport {
    let files = RootedProbe(
      base: self.files, roots: [layout.home.path] + request.projects.map(\.path))
    var notes = Notes()
    let commline = commline(&notes, files: files)
    let mailKit = MailKitReader(
      home: layout.home, settingsFolder: environment["AGENT_MAIL_SETTINGS_DIR"], files: files
    ).read(&notes)
    let walk = ProjectWalk(files: files, limit: walkLimit).walk(request.projects, notes: &notes)
    let reader = ClientReader(
      home: layout.home, environment: environment, files: files, projectFiles: walk.files)
    let clients = reader.read(&notes)
    let sharedFiles = reader.sharedFiles(&notes)
    let mailboxes = MailboxReader(files: files, store: layout.storeFolder.path).read(
      named: request.mailboxes.map(\.path) + walk.files.filter(\.isMailbox).map(\.path),
      agents: mailKit.agents, notes: &notes)
    return DiscoveryReport(
      platform: platform, commline: commline, mailKit: mailKit, clients: clients,
      sharedFiles: sharedFiles, mailboxes: mailboxes, truncated: walk.truncated,
      unknown: notes.unknown)
  }

  private var platform: PlatformFinding {
    PlatformFinding(
      os: "macOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion)",
      supported: system.majorVersion >= PlatformFinding.minimumMajorVersion)
  }

  private func commline(_ notes: inout Notes, files: any FileProbe) -> CommlineFinding {
    let manifest = notes.presence(of: layout.manifestURL.path, using: files)
    let binary = notes.presence(of: layout.clientBinary.path, using: files)
    let store = notes.presence(of: layout.storeFolder.path, using: files)
    let token = notes.presence(of: layout.ownerTokenURL.path, using: files)
    return CommlineFinding(
      state: state(installed: [manifest, binary, store], notes: &notes),
      binary: binary == true ? layout.clientBinary.path : nil,
      store: store == true ? layout.storeFolder.path : nil,
      ownerTokenPresent: token)
  }

  /// `installed` holds, per part of an install, whether it is there; nil where that is not known.
  private func state(installed: [Bool?], notes: inout Notes) -> CommlineFinding.State {
    let job: LoadedJob?
    do {
      job = try launchd.loadedJob(label: HostLayout.launchAgentLabel, userID: userID)
    } catch {
      notes.add(layout.plistURL.path, "launchd gave no answer: \(error)")
      return .unknown
    }
    if let job {
      guard job.programPath == layout.serviceBinary.path else {
        notes.add(job.plistPath, "the loaded service was not installed in this home")
        return .unknown
      }
      return .running
    }
    if installed.contains(nil) { return .unknown }
    return installed.contains(true) ? .stopped : .absent
  }
}

/// Collects what could not be understood while the machine is read.
struct Notes {
  private(set) var unknown: [UnknownFinding] = []

  mutating func add(_ path: String, _ why: String) {
    unknown.append(UnknownFinding(path: path, why: why))
  }

  /// Nil when the path cannot be judged, which is then listed with the reason.
  mutating func presence(of path: String, using files: any FileProbe) -> Bool? {
    switch files.kind(of: path) {
    case .absent: return false
    case .file, .folder: return true
    case .link:
      add(path, "is a link, which is not followed")
      return nil
    case .other:
      add(path, "is neither a file nor a folder")
      return nil
    case .unreadable(let reason):
      add(path, reason)
      return nil
    }
  }
}
