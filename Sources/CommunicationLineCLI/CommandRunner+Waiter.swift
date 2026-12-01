import CommunicationLineWire
import Foundation

extension CommandRunner {
  /// How long the waiter pauses before it tries the service again.
  private static let reconnectPause: TimeInterval = 1

  /// Repeats `wait` until mail is waiting. A timeout only starts the next cycle; a service that is
  /// restarting is tried again; a refusal ends the wait, and so does a store folder that is gone.
  func waitUntilMail(_ request: WireRequest, socket: String) -> Int32 {
    let folder = (socket as NSString).deletingLastPathComponent
    while true {
      do {
        let started = environment.now()
        let response = try connect(socket).exchange(request)
        if let failure = response.failure {
          standardError("commline: \(failure.code.rawValue): \(failure.message)")
          return CommandExitStatus(failureClass: failure.code.errorClass).rawValue
        }
        if case .object(let fields)? = response.result, fields["outcome"] == .string("mail") {
          standardOutput("mail")
          return CommandExitStatus.success.rawValue
        }
        if case .object(let fields)? = response.result, fields["outcome"] == .string("timeout") {
          // A wait that returns at once (`messaging.wait` set to 0) must not become a busy loop.
          if environment.now().timeIntervalSince(started) < Self.reconnectPause {
            environment.pause(Self.reconnectPause)
          }
          continue
        }
        // An answer that is neither: do not spin on it.
        environment.pause(Self.reconnectPause)
      } catch ServiceConnectionError.unreachable(let reason) {
        guard environment.directoryExists(folder) else { return notInstalled(folder) }
        standardError("commline: the service is not reachable, trying again: \(reason)")
        environment.pause(Self.reconnectPause)
      } catch ServiceConnectionError.invalidResponse {
        guard environment.directoryExists(folder) else { return notInstalled(folder) }
        environment.pause(Self.reconnectPause)
      } catch ServiceConnectionError.pathTooLong(let path) {
        standardError(
          "commline: the socket path is too long and waiting longer will not help: \(path)")
        return CommandExitStatus.failure.rawValue
      } catch {
        standardError("commline: \(error)")
        return CommandExitStatus.failure.rawValue
      }
    }
  }

  private func notInstalled(_ folder: String) -> Int32 {
    standardError("commline: not installed here: the store folder \(folder) does not exist")
    return CommandExitStatus.notInstalled.rawValue
  }
}
