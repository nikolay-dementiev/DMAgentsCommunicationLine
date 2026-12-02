import CommunicationLineWire
import Foundation

extension CommandRunner {
  /// How long the waiter pauses before it tries the service again.
  private static let reconnectPause: TimeInterval = 1

  /// How many answers in a row may be neither mail nor a timeout before the wait gives up.
  private static let badAnswerLimit = 10

  /// Repeats `wait` until mail is waiting. A timeout only starts the next cycle; a service that is
  /// restarting is tried again; a refusal ends the wait, and so does a store folder that is gone, and
  /// so do `badAnswerLimit` answers in a row that are neither mail nor a timeout.
  func waitUntilMail(
    _ request: WireRequest, socket: String, asJSON: Bool, report: FailureReport
  ) -> Int32 {
    let folder = (socket as NSString).deletingLastPathComponent
    var badAnswers = 0
    while true {
      do {
        let started = environment.now()
        let response = try connect(socket).exchange(request)
        if let failure = response.failure { return report.report(CommandFailure(failure)) }
        if case .object(let fields)? = response.result, fields["outcome"] == .string("mail") {
          guard asJSON else {
            standardOutput("mail")
            return CommandExitStatus.success.rawValue
          }
          do {
            standardOutput(try Renderer.json(.object(fields), encode: report.encode))
          } catch {
            return report.report(
              CommandFailure(.commlineFailed, "cannot encode the answer: \(error)"))
          }
          return CommandExitStatus.success.rawValue
        }
        if case .object(let fields)? = response.result, fields["outcome"] == .string("timeout") {
          badAnswers = 0
          // A wait that returns at once (`messaging.wait` set to 0) must not become a busy loop.
          if environment.now().timeIntervalSince(started) < Self.reconnectPause {
            environment.pause(Self.reconnectPause)
          }
          continue
        }
        // An answer that is neither: do not spin on it, and do not wait on it for ever.
        badAnswers += 1
        if badAnswers >= Self.badAnswerLimit {
          return tooManyBadAnswers(last: Self.shortened(response.result), report)
        }
        environment.pause(Self.reconnectPause)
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

  private func notInstalled(_ folder: String, _ report: FailureReport) -> Int32 {
    report.report(
      CommandFailure(
        .notInstalled, "not installed here: the store folder \(folder) does not exist"))
  }
}
