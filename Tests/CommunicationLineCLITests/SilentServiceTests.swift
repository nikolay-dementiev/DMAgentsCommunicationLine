import CommunicationLineWire
import Darwin
import Foundation
import Testing

/// The client against a socket that takes a connection and then says nothing.
struct SilentServiceTests {
  private final class Outcome: @unchecked Sendable {
    var error: (any Error)?
  }

  @Test func test_anExchangeWithADeadline_givesUpWhenNothingAnswers() async throws {
    let path = "/tmp/cls-" + UUID().uuidString.prefix(8).lowercased()
    let listening = try UnixSocket.makeStreamSocket()
    defer {
      close(listening)
      unlink(path)
    }
    let bound = try UnixSocket.withAddress(path: path) { bind(listening, $0, $1) }
    try #require(bound == 0 && listen(listening, 4) == 0, "a socket that listens: \(errno)")
    let outcome = Outcome()
    let done = DispatchSemaphore(value: 0)

    Thread.detachNewThread {
      do {
        _ = try SocketServiceConnection(socketPath: path).exchange(
          WireRequest(token: nil, operation: "events", arguments: [:]),
          deadline: Date().addingTimeInterval(0.3))
      } catch {
        outcome.error = error
      }
      done.signal()
    }
    let returned = await offPool { done.wait(timeout: .now() + 20) == .success }

    #expect(returned, "the deadline ends the exchange")
    let unreachable =
      if case .unreachable? = outcome.error as? ServiceConnectionError { true } else { false }
    #expect(
      unreachable, "and it says the service did not answer: \(String(describing: outcome.error))")
  }
}
