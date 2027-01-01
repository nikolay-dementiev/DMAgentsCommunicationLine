import CommunicationLineInstall
import CommunicationLineSetup
import CommunicationLineWire
import Foundation

extension SystemHostCommands {
  public func doctor(
    home: String?, roundTrip: Bool, ownerToken: (String) throws -> String, asJSON: Bool,
    also: () -> [DoctorCheck]
  ) throws -> DoctorOutput {
    let layout = layout(for: home)
    let tokenPath = layout.ownerTokenURL.path
    let report = try withoutActuallyEscaping(ownerToken) { ownerToken in
      let doctor = Doctor(
        home: layout.home, connect: connect, ownerToken: { try ownerToken(tokenPath) },
        programs: CapturedPrograms(home: layout.home.path), moved: moved(home))
      var checked = try doctor.run()
      if roundTrip {
        let sent = try doctor.roundTrip(
          prompt: Person(isInteractive: interactive, answer: askPerson),
          clean: { Renderer.escaped($0) })
        checked = DoctorReport(
          checks: checked.checks + sent, notes: checked.notes,
          sent: sent.contains { $0.state != .notChecked })
      }
      return DoctorReport(
        checks: checked.checks + also(), notes: checked.notes, sent: checked.sent)
    }
    let problems = report.problems > 0
    if asJSON {
      return DoctorOutput(lines: [try Self.line(report.jsonValue)], problems: problems)
    }
    var lines = report.lines { Renderer.escaped($0) }
    if !report.notes.isEmpty {
      lines += Self.lines(discovery(home: home, projects: [], mailboxes: []))
    }
    return DoctorOutput(lines: lines, problems: problems)
  }
}

/// Runs an installed program and takes what it says. It gets no variable of the caller but the
/// home, and is stopped when it does not end.
struct CapturedPrograms: DoctorPrograms {
  let home: String

  private static let limit = 60.0

  func output(of program: String, _ arguments: [String]) throws -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = arguments
    process.environment = ["HOME": home, "PATH": "/usr/bin:/bin"]
    let pipe = Pipe()
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    let watchdog = DispatchWorkItem {
      guard process.isRunning else { return }
      // A program that does not heed the polite signal must not keep the doctor waiting.
      kill(process.processIdentifier, SIGKILL)
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + Self.limit, execute: watchdog)
    defer { watchdog.cancel() }
    let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data.prefix(1 << 20), as: UTF8.self))
  }
}
