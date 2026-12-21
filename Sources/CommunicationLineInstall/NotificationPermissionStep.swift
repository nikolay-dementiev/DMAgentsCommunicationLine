import Foundation

/// Has `commline.app` ask macOS for the permission to show notifications, with the person there to
/// answer, and says what the system allows afterwards.
public struct NotificationPermissionStep {
  private struct Answer: Decodable {
    var authorization: String
    var style: String
    var readAtMs: Int64
  }

  private static let settingsPlace = "System Settings, Notifications, commline"

  let bundle: NotifierBundle
  let tools: any CommandRunning
  let now: @Sendable () -> Date

  public init(
    home: URL, tools: any CommandRunning = ProcessRunner(),
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    bundle = NotifierBundle(mail: MailLayout(home: home), tools: tools)
    self.tools = tools
    self.now = now
  }

  public func run(hasTerminal: Bool) -> [String] {
    guard (try? FileKind(at: bundle.app)) == .folder else {
      return ["notifications: the program is not installed; run commline install"]
    }
    guard hasTerminal else {
      return ["notifications: run \(MailWakeJob.enableCommand) in a terminal to be asked"]
    }
    let asked = Int64(now().timeIntervalSince1970 * 1000)
    do {
      let result = try tools.run(
        "/usr/bin/open", ["-n", "-W", "-a", bundle.app.path, "--args", "--ask"])
      let file = bundle.folder.appendingPathComponent("exchange/settings.json")
      guard result.status == 0, try FileKind(at: file) == .file else {
        return [Self.notAsked("\(result.status) \(result.output)")]
      }
      let answer = try JSONDecoder().decode(Answer.self, from: Data(contentsOf: file))
      guard answer.readAtMs >= asked else { return [Self.notAsked("no new answer")] }
      return [Self.words(answer)]
    } catch {
      return [Self.notAsked("\(error)")]
    }
  }

  private static func notAsked(_ reason: String) -> String {
    "notifications: macOS could not be asked (\(reason)); see \(settingsPlace)"
  }

  private static func words(_ answer: Answer) -> String {
    switch (answer.authorization, answer.style) {
    case ("denied", _): return "notifications: refused: \(settingsPlace)"
    case ("authorized", "banner"), ("authorized", "alert"):
      return "notifications: allowed (to change it: \(settingsPlace))"
    case ("authorized", _), ("provisional", _):
      return "notifications: allowed, but nothing is shown on screen: \(settingsPlace), "
        + "choose Banners or Alerts"
    default: return "notifications: macOS did not record an answer; see \(settingsPlace)"
    }
  }
}
