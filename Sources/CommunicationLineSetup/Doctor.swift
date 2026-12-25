import CommunicationLineInstall
import CommunicationLineWire
import Foundation

/// Runs a program and gives its exit status and standard output.
public protocol DoctorPrograms {
  func output(of program: String, _ arguments: [String]) throws -> (status: Int32, output: String)
}

/// Says for every agent `setup` made whether mail reaches it, and changes nothing.
public struct Doctor {
  let home: URL
  let files: any FileProbe
  let access: any AccessProbe
  let connect: (String) -> any ServiceConnection
  let ownerToken: () throws -> String
  let programs: any DoctorPrograms
  let moved: Set<ClientID>
  let now: Date

  public init(
    home: URL, connect: @escaping (String) -> any ServiceConnection,
    ownerToken: @escaping () throws -> String, programs: any DoctorPrograms,
    moved: Set<ClientID> = [], files: any FileProbe = DiskFileProbe(),
    access: any AccessProbe = DiskAccessProbe(), now: Date = Date()
  ) {
    self.home = home.standardizedFileURL
    self.connect = connect
    self.ownerToken = ownerToken
    self.programs = programs
    self.moved = moved
    self.files = files
    self.access = access
    self.now = now
  }

  var layout: HostLayout { HostLayout(home: home) }
  var mail: MailLayout { MailLayout(home: home) }

  /// The installed `commline`, which is not on the path.
  var commlineProgram: String {
    FileManager.default.isExecutableFile(atPath: layout.clientBinary.path)
      ? layout.clientBinary.path : "commline"
  }

  /// A `setup` command of this `commline`, on the home that was looked at.
  func setupCommand(_ words: [String]) -> [String] {
    [commlineProgram, "setup"] + words + homeWords
  }

  var atHome: String { homeWords.isEmpty ? "" : " " + ShellLine.of(homeWords) }

  private var reinstall: String {
    "install commline again (`commline install\(atHome)` from its release)"
  }

  /// Names the home that was looked at, when it is not the person's own: a command without it
  /// would change that one.
  var homeWords: [String] {
    home.path == FileManager.default.homeDirectoryForCurrentUser.path ? [] : ["--home", home.path]
  }

  func mailProgram(_ name: String) -> String {
    mail.binFolder.appendingPathComponent(name).path
  }

  public func run() throws -> DoctorReport {
    let records = try DoctorRecords.read(home: home)
    var checks = records.unreadable.map {
      DoctorCheck.problem(
        "records", "Records", "a record cannot be read: \($0)",
        look: "open the file; moving it aside and setting up again starts it anew")
    }
    checks += records.unfinished.map { run in
      .problem(
        "records", "Records",
        run.partlyUndone
          ? "the plan of \(run.groups) is partly undone"
          : "apply of the plan of \(run.groups) did not finish; run it again",
        fix: setupCommand([run.partlyUndone ? "undo" : "apply", "--plan", run.plan]),
        look: run.partlyUndone
          ? "undo names what it keeps and why; that stays until you take it back yourself" : "")
    }
    guard !records.agents.isEmpty else {
      return DoctorReport(
        checks: checks,
        notes: records.unreadable.isEmpty && records.unfinished.isEmpty
          ? ["Nothing was set up by `commline setup` on this Mac."] : [])
    }
    checks += installed(records.agents)
    let commline = records.agents.filter { !$0.onFile }
    let store = commline.isEmpty ? nil : service(&checks)
    let settings = mailSettings(records.agents)
    for agent in records.agents {
      if !agent.onFile { checks += onCommline(agent, store: store) }
      checks += inMailSettings(agent, statuses: settings)
      checks += instructions(agent)
      checks += hook(agent)
      let fine = checks.contains {
        $0.id == "agent.mail_settings" && $0.subject == agent.name && $0.state == .ok
      }
      checks.append(recentError(agent, fineNow: fine))
      if agent.answers.instructionFile == nil, !agent.answers.hook {
        checks.append(
          .notChecked(
            "agent.delivery", agent.name,
            "whether it looks for mail: setup gave it no mail section and no hook"))
      }
    }
    checks += unknownMarkers(records.agents)
    return DoctorReport(checks: checks)
  }

  // MARK: - Programs

  private func installed(_ agents: [DoctorRecords.Agent]) -> [DoctorCheck] {
    let commline = agents.contains { !$0.onFile }
    var needed = ["agent-mail", "mail-settings", "mail-status"].map(mailProgram)
    if agents.contains(where: { $0.answers.hook }) { needed.append(mailProgram("mail-hook")) }
    if commline { needed += [layout.clientBinary.path, layout.serviceBinary.path] }
    let missing = needed.filter { !FileManager.default.isExecutableFile(atPath: $0) }
    guard missing.isEmpty else {
      return [
        .problem(
          "programs", "Programs", "not there or not runnable: \(missing.joined(separator: ", "))",
          look: commline
            ? reinstall
            : "install the mail programs again (`commline install --mail-only\(atHome)` from "
              + "the release)")
      ]
    }
    var versions: [String] = []
    for program in [mailProgram("mail-settings")] + (commline ? [layout.clientBinary.path] : []) {
      do {
        let answer = try programs.output(of: program, ["--version"])
        guard answer.status == 0,
          let version = answer.output.split(whereSeparator: \.isWhitespace).last
        else {
          return [
            .problem(
              "programs", "Programs", "\(program) does not say its version",
              look: reinstall)
          ]
        }
        versions.append(String(version))
      } catch {
        return [
          .problem(
            "programs", "Programs", "\(program) cannot be run: \(error)",
            look: reinstall)
        ]
      }
    }
    guard Set(versions).count == 1 else {
      return [
        .problem(
          "programs", "Programs",
          "the mail tools are \(versions[0]) and commline is \(versions.last ?? "")",
          look: "install commline again, so that both are one version")
      ]
    }
    return [.ok("programs", "Programs", "version \(versions[0])")]
  }
}
