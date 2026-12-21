import CommunicationLineInstall
import Foundation
import Testing

/// Stands for `open` and the program it starts, which leaves what the system allows in a file.
private final class Answering: CommandRunning, @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [[String]] = []
  let file: URL
  var answer: String?
  var calls: [[String]] { lock.withLock { recorded } }

  init(file: URL) { self.file = file }

  func run(_ executable: String, _ arguments: [String]) throws -> CommandResult {
    lock.withLock { recorded.append([executable] + arguments) }
    if let answer {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(answer.utf8).write(to: file)
    }
    return CommandResult(status: 0, output: "")
  }
}

private struct Rig {
  let home: TemporaryHome
  let tools: Answering
  var folder: URL {
    home.url.appendingPathComponent("Library/Application Support/agent-mail/notifier")
  }
  var app: URL { folder.appendingPathComponent("commline.app") }

  init(installed: Bool = true) throws {
    home = try TemporaryHome()
    tools = Answering(
      file: home.url.appendingPathComponent(
        "Library/Application Support/agent-mail/notifier/exchange/settings.json"))
    if installed {
      try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    }
  }

  func ask(terminal: Bool = true) -> [String] {
    NotificationPermissionStep(
      home: home.url, tools: tools, now: { Date(timeIntervalSince1970: 100) }
    ).run(hasTerminal: terminal)
  }

  static func answer(_ authorization: String, _ style: String, readAt: Int = 100_000) -> String {
    #"{"version":1,"authorization":"\#(authorization)","style":"\#(style)","#
      + #""previews":"always","readAtMs":\#(readAt)}"#
  }
}

struct NotificationPermissionStepTests {
  @Test func test_withATerminal_theProgramAsks_andItsAnswerIsSaid() throws {
    let cases = [
      ("authorized", "banner", "notifications: allowed"),
      ("authorized", "none", "choose Banners or Alerts"),
      ("provisional", "banner", "choose Banners or Alerts"),
      ("denied", "none", "notifications: refused"),
      ("not_determined", "none", "macOS did not record an answer"),
    ]
    for (authorization, style, expected) in cases {
      let rig = try Rig()
      rig.tools.answer = Rig.answer(authorization, style)

      let lines = rig.ask()

      #expect(lines.joined().contains(expected), "\(authorization) \(style): \(lines)")
      #expect(
        rig.tools.calls == [["/usr/bin/open", "-n", "-W", "-a", rig.app.path, "--args", "--ask"]],
        "the program is started once and waited for")
    }
  }

  @Test func test_withoutATerminal_orWithoutTheProgram_nothingIsAsked() throws {
    let background = try Rig()
    let bare = try Rig(installed: false)

    let quiet = background.ask(terminal: false)
    let missing = bare.ask()

    #expect(background.tools.calls.isEmpty, "a background run never asks")
    #expect(quiet.joined().contains("in a terminal"), "and says how to be asked: \(quiet)")
    #expect(bare.tools.calls.isEmpty, "nothing to start")
    #expect(missing.joined().contains("commline install"), "says what to run: \(missing)")
  }

  @Test func test_anOldAnswer_isNotTakenForANewOne() throws {
    let rig = try Rig()
    rig.tools.answer = Rig.answer("authorized", "banner", readAt: 50_000)

    let lines = rig.ask()

    #expect(lines.joined().contains("could not be asked"), "the file is from earlier: \(lines)")
  }
}
