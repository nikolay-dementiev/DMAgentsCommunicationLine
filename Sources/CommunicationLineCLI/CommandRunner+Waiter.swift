import CommunicationLineWire
import Foundation

extension CommandRunner {
  /// How long the waiter pauses before it tries the service again.
  private static let reconnectPause: TimeInterval = 1

  /// How many answers in a row may be neither mail nor a timeout before the wait gives up.
  private static let badAnswerLimit = 10

  /// What an answer means to a command that waits.
  enum WaitStep {
    /// The wait is over, with this exit status.
    case over(Int32)
    /// A healthy answer that only says not yet.
    case notYet
    /// Neither: counted, so that it is not waited on for ever.
    case unexpected(WireValue?)
  }

  /// Repeats `wait` until mail is waiting. A timeout only starts the next cycle.
  func waitUntilMail(
    _ request: WireRequest, socket: String, asJSON: Bool, report: FailureReport
  ) -> Int32 {
    askUntilOver(request, socket: socket, report: report) { response in
      if let failure = response.failure { return .over(report.report(CommandFailure(failure))) }
      guard case .object(let fields)? = response.result else {
        return .unexpected(response.result)
      }
      if fields["outcome"] == .string("timeout") { return .notYet }
      guard fields["outcome"] == .string("mail") else { return .unexpected(response.result) }
      guard asJSON else {
        standardOutput("mail")
        return .over(CommandExitStatus.success.rawValue)
      }
      do {
        standardOutput(try Renderer.json(.object(fields), encode: report.encode))
      } catch {
        return .over(
          report.report(CommandFailure(.commlineFailed, "cannot encode the answer: \(error)")))
      }
      return .over(CommandExitStatus.success.rawValue)
    }
  }

  /// Asks again until `take` says the wait is over. A service that is restarting is tried again; a
  /// store folder that is gone ends the wait, and so do `badAnswerLimit` answers in a row that say
  /// nothing.
  func askUntilOver(
    _ request: WireRequest, socket: String, report: FailureReport,
    take: (WireResponse) -> WaitStep
  ) -> Int32 {
    let folder = (socket as NSString).deletingLastPathComponent
    var badAnswers = 0
    while true {
      do {
        let started = environment.now()
        switch take(try connect(socket).exchange(request)) {
        case .over(let status):
          return status
        case .notYet:
          badAnswers = 0
          // A wait that returns at once (`messaging.wait` set to 0) must not become a busy loop.
          if environment.now().timeIntervalSince(started) < Self.reconnectPause {
            environment.pause(Self.reconnectPause)
          }
        case .unexpected(let result):
          // Do not spin on it, and do not wait on it for ever.
          badAnswers += 1
          if badAnswers >= Self.badAnswerLimit {
            return tooManyBadAnswers(last: Self.shortened(result), report)
          }
          environment.pause(Self.reconnectPause)
        }
      } catch ServiceConnectionError.unreachable(let reason) {
        guard environment.directoryExists(folder) else { return notInstalled(folder, report) }
        badAnswers = 0
        report.notice("commline: the service is not reachable, trying again: \(reason)")
        environment.pause(Self.reconnectPause)
      } catch ServiceConnectionError.invalidResponse {
        guard environment.directoryExists(folder) else { return notInstalled(folder, report) }
        badAnswers += 1
        if badAnswers >= Self.badAnswerLimit {
          return tooManyBadAnswers(last: "an answer that could not be read", report)
        }
        environment.pause(Self.reconnectPause)
      } catch ServiceConnectionError.pathTooLong(let path) {
        return report.report(
          CommandFailure(
            .socketPathTooLong,
            "the socket path is too long and waiting longer will not help: \(path)"))
      } catch {
        return report.report(CommandFailure(.commlineFailed, "\(error)"))
      }
    }
  }

  /// The answer as one bounded line, so that an odd answer cannot flood the message.
  private static func shortened(_ result: WireValue?) -> String {
    let text = result.map { "\($0)" } ?? "no result"
    let line = text.unicodeScalars
      .map { $0.properties.generalCategory == .control ? " " : String($0) }.joined()
    return line.count > 200 ? String(line.prefix(200)) + "..." : line
  }

  private func tooManyBadAnswers(last: String, _ report: FailureReport) -> Int32 {
    report.report(
      CommandFailure(
        .invalidResponse,
        "the service answered \(Self.badAnswerLimit) times in a row with something that is "
          + "not mail or a timeout; the last answer was: \(last)"))
  }

  func notInstalled(_ folder: String, _ report: FailureReport) -> Int32 {
    report.report(
      CommandFailure(
        .notInstalled, "not installed here: the store folder \(folder) does not exist"))
  }
}
