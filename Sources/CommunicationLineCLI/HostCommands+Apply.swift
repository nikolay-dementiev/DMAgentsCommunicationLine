import CommunicationLineInstall
import CommunicationLineSetup
import CommunicationLineWire
import Darwin
import Foundation

/// Runs a program on the terminal of the caller and waits for it. The child stays in the process
/// group of the caller, so that it can ask the person itself.
public enum ForegroundProgram {
  private static let signalOffset: Int32 = 128

  public static func run(_ path: String, _ arguments: [String]) throws -> Int32 {
    var argv = ([path] + arguments).map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    var child: pid_t = 0
    let spawned = posix_spawn(&child, path, nil, nil, &argv, environ)
    guard spawned == 0 else {
      throw ApplyIncomplete(reason: "\(path) cannot be run: \(String(cString: strerror(spawned)))")
    }
    var status: Int32 = 0
    while waitpid(child, &status, 0) < 0 {
      guard errno == EINTR else {
        throw ApplyIncomplete(reason: "\(path) was lost: \(String(cString: strerror(errno)))")
      }
    }
    return status & 0x7F == 0 ? (status >> 8) & 0xFF : signalOffset + (status & 0x7F)
  }
}

private struct Person: ConsentPrompt {
  let isInteractive: Bool
  let answer: @Sendable (String) -> String?

  func ask(_ question: String) -> String? { answer(question) }
}

private struct Programs: ApplyRunner {
  let installer: () throws -> Void
  let tool: String
  let run: @Sendable (String, [String]) throws -> Int32

  func installMail() throws { try installer() }

  func mailToolIsThisRelease() -> Bool { true }

  func mailSettings(planFile: String, sha256: String, settingsFolder: String) throws -> Int32 {
    try run(
      tool,
      [
        "apply", "--plan", planFile, "--plan-sha256", sha256, "--settings-dir", settingsFolder,
      ])
  }
}

extension SystemHostCommands {
  private static let planLimit = 1 << 20

  public func apply(
    home: String?, planFile: String, ownerToken: (String) throws -> String, asJSON: Bool
  ) throws -> [String] {
    let data: Data
    do {
      data = try DiskFileProbe().contents(of: planFile, limit: Self.planLimit)
    } catch {
      throw PlanInvalid(reason: "cannot be read: \(error)")
    }
    let layout = layout(for: home)
    let installer = Installer(
      layout: layout, executableFolder: programs, userID: user, launchd: control,
      readiness: probe, connect: connect)
    let runner = Programs(
      installer: { _ = try installer.installMailPrograms() },
      tool: MailLayout(home: layout.home).binFolder.appendingPathComponent("mail-settings").path,
      run: runTool)
    let ownerTokenPath = layout.ownerTokenURL.path
    // The token is read inside the closure and lives only as long as the three questions.
    let outcome = try withoutActuallyEscaping(ownerToken) { ownerToken in
      try SetupApply(
        home: layout.home,
        otherHome: layout.home.standardizedFileURL.path
          != self.layout(for: nil).home.standardizedFileURL.path,
        prompt: Person(isInteractive: interactive, answer: askPerson),
        runner: runner, clean: { Renderer.escaped($0) },
        discover: { discovery(home: home, projects: [], mailboxes: $0) },
        existing: { report in
          report.commline.state == .running
            ? try held(by: layout, token: ownerToken(ownerTokenPath)) : ExistingAccess()
        }
      ).run(data, path: planFile)
    }
    let result = outcome == .applied ? "applied" : "already_applied"
    if asJSON {
      return [
        try Self.line(
          .object(["version": .integer(1), "result": .string(result)]))
      ]
    }
    return [
      outcome == .applied
        ? "applied: every step of the plan is done"
        : "already applied: nothing was run"
    ]
  }
}
