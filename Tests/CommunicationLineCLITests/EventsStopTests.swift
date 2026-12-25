import CommunicationLineCLI
import CommunicationLineWire
import Foundation
import Testing

private final class Said: @unchecked Sendable {
  private let lock = NSLock()
  private var lines = ""

  var text: String { lock.withLock { lines } }

  func append(_ line: String) { lock.withLock { lines += line } }
}

/// Signals that a test sends itself; ending only records which one.
private final class FakeStopSignals: StopSignals, @unchecked Sendable {
  private let lock = NSLock()
  private var stop: (@Sendable (Int32) -> Void)?
  private var endedBy: [Int32] = []

  /// Signalled when the run asks to end by a signal.
  let ending = DispatchSemaphore(value: 0)

  var ended: [Int32] { lock.withLock { endedBy } }

  var isWatched: Bool { lock.withLock { stop != nil } }

  func watch(_ stop: @escaping @Sendable (Int32) -> Void) { lock.withLock { self.stop = stop } }

  func end(by signal: Int32) {
    lock.withLock { endedBy.append(signal) }
    ending.signal()
  }

  func send(_ number: Int32) {
    let stop = lock.withLock { self.stop }
    Thread.detachNewThread { stop?(number) }
  }
}

/// A service whose parked request is answered only when the test says so, or by the end of its run.
private final class ParkingService: ServiceConnection, @unchecked Sendable {
  let release = DispatchSemaphore(value: 0)
  let signals: FakeStopSignals
  /// Whether a request that ends the run is answered at all.
  let answersEnd: Bool
  /// The refusal that answers a request that ends the run, if it is refused.
  var refusal: String?
  /// Whether the parked request is where the signal comes and waits for the end of the run.
  var parks = true
  /// Whether the signal comes during the first request of the run instead.
  var signalsDuringHistory = false
  private let lock = NSLock()
  private var seen: [String] = []

  var requests: [String] { lock.withLock { seen } }

  init(signals: FakeStopSignals, answersEnd: Bool) {
    self.signals = signals
    self.answersEnd = answersEnd
  }

  /// Bounded, so that a mistake in the runner fails the test and does not hang it.
  private func hold() { _ = release.wait(timeout: .now() + 30) }

  /// This double does not look at a deadline: the ending must not depend on it.
  func exchange(_ request: WireRequest) throws -> WireResponse {
    let kind =
      request.arguments["end"] != nil ? "end" : request.arguments["wait"] != nil ? "parked" : "page"
    lock.withLock { seen.append(kind) }
    if kind == "page", signalsDuringHistory, signals.isWatched {
      signals.send(SIGTERM)
      hold()
    }
    if kind == "parked", parks {
      signals.send(SIGTERM)
      hold()
    }
    if kind == "end" {
      guard answersEnd else {
        hold()
        throw ServiceConnectionError.unreachable("gone")
      }
      release.signal()
      if let refusal { return .failure(code: .tokenRevoked, message: refusal) }
    }
    return .success(
      .object([
        "version": .integer(1), "events": .array([]), "through": .integer(0), "head": .integer(0),
      ]))
  }
}

/// A follower that a signal stops.
struct EventsStopTests {
  private func follow(
    _ service: ParkingService, outputClosed: @escaping @Sendable () -> Bool = { false }
  ) async -> (status: Int32, errors: String) {
    await offPool {
      let file = TokenFileFixture()
      defer { file.remove() }
      let errors = Said()
      let runner = CommandRunner(
        connect: { _ in service }, tokenReader: TokenReader(standardInput: { nil }),
        standardOutput: { _ in }, standardError: { errors.append($0) },
        host: FakeHost(result: .success([])),
        environment: RunnerEnvironment(
          pause: { _ in }, directoryExists: { _ in true }, outputClosed: outputClosed,
          stopSignals: service.signals, stopLimit: 0.5))
      let status = runner.run(
        ["--store", "/tmp/cl-store", "--token-file", file.path, "events", "--json", "--follow"])
      return (status, errors.text)
    }
  }

  @Test(.timeLimit(.minutes(1)))
  func test_aSignal_givesThePlaceBack_andNoFurtherRequestIsSent() async {
    let service = ParkingService(signals: FakeStopSignals(), answersEnd: true)

    let outcome = await follow(service)

    #expect(outcome.status == 128 + SIGTERM, "\(outcome.errors)")
    #expect(service.signals.ended == [SIGTERM], "ended by that signal")
    #expect(
      Array(service.requests.prefix(3)) == ["page", "parked", "end"],
      "the parked request is ended: \(service.requests)")
    #expect(
      service.requests.dropFirst(2).allSatisfy { $0 == "end" },
      "nothing takes the place again: \(service.requests)")
    #expect(
      service.requests.filter { $0 == "end" }.count >= 2,
      "one more end once the parked request has answered: \(service.requests)")
  }

  @Test(.timeLimit(.minutes(1)))
  func test_aSignalDuringTheFirstRequest_givesThePlaceBack() async {
    let service = ParkingService(signals: FakeStopSignals(), answersEnd: true)
    service.signalsDuringHistory = true
    service.parks = false

    let running = Task { await follow(service) }
    let ended = await offPool { service.signals.ending.wait(timeout: .now() + 10) == .success }
    service.release.signal()
    // A run that did not watch for the signal is stopped here, so that the test ends.
    if !ended { running.cancel() }

    #expect(ended, "the first request is watched: \(service.requests)")
    guard ended else { return }
    let outcome = await running.value
    #expect(outcome.status == 128 + SIGTERM, "\(outcome.errors)")
    #expect(service.requests.prefix(2) == ["page", "end"], "\(service.requests)")
  }

  @Test(.timeLimit(.minutes(1)))
  func test_aServiceThatDoesNotAnswer_doesNotHoldTheEnding() async {
    let service = ParkingService(signals: FakeStopSignals(), answersEnd: false)
    let running = Task { await follow(service) }

    // Neither the parked request nor the one that ends the run has returned at this point.
    let ended = await offPool { service.signals.ending.wait(timeout: .now() + 10) == .success }
    service.release.signal()
    service.release.signal()
    let outcome = await running.value

    #expect(ended, "ended without an answer: \(outcome.errors)")
    #expect(service.signals.ended == [SIGTERM], "by that signal")
    #expect(outcome.errors.contains("was not given back"), "and says so: \(outcome.errors)")
  }
}

extension EventsStopTests {
  @Test(.timeLimit(.minutes(1)))
  func test_aRefusedEnd_isSaid() async {
    let service = ParkingService(signals: FakeStopSignals(), answersEnd: true)
    service.refusal = "no such credential"

    let outcome = await follow(service)

    #expect(outcome.errors.contains("no such credential"), "\(outcome.errors)")
  }

  /// Ctrl-C reaches the reader of the pipe too: the run sees its output closed while it stops.
  @Test(.timeLimit(.minutes(1)))
  func test_aSignalThatClosesTheReaderToo_stillEndsByTheSignal() async {
    let signals = FakeStopSignals()
    let service = ParkingService(signals: signals, answersEnd: true)
    service.parks = false

    let outcome = await follow(service) {
      guard service.requests.contains("parked") else { return false }
      signals.send(SIGINT)
      _ = signals.ending.wait(timeout: .now() + 10)
      return true
    }

    #expect(outcome.status == 128 + SIGINT, "\(outcome.errors)")
    #expect(signals.ended == [SIGINT], "by that signal")
  }
}
