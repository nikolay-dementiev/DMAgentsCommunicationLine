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

  /// Every signal the run asks to end by, as an event.
  let endings: AsyncStream<Int32>
  private let endingEvents: AsyncStream<Int32>.Continuation
  /// The same moment, for a double that waits on a thread of the run itself.
  let endedOnItsThread = DispatchSemaphore(value: 0)
  /// Runs at that moment, on the thread that asks.
  var atEnding: @Sendable () -> Void = {}

  init() { (endings, endingEvents) = AsyncStream.makeStream() }

  var ended: [Int32] { lock.withLock { endedBy } }

  var isWatched: Bool { lock.withLock { stop != nil } }

  func watch(_ stop: @escaping @Sendable (Int32) -> Void) { lock.withLock { self.stop = stop } }

  func end(by signal: Int32) {
    lock.withLock { endedBy.append(signal) }
    atEnding()
    endingEvents.yield(signal)
    endedOnItsThread.signal()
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
  private var returned: [String] = []
  private var returnedByTheEnding: [String]?
  private var isAbandoned = false

  var requests: [String] { lock.withLock { seen } }

  /// The requests that had returned when the run asked to end.
  var returnedAtEnding: [String]? { lock.withLock { returnedByTheEnding } }

  init(signals: FakeStopSignals, answersEnd: Bool) {
    self.signals = signals
    self.answersEnd = answersEnd
    signals.atEnding = { [weak self] in
      self?.lock.withLock { self?.returnedByTheEnding = self?.returned }
    }
  }

  /// Returns only when the test releases it: a run that waits for the answer must not look right
  /// after a while.
  private func hold() { release.wait() }

  /// For a test that its time limit cancels: every held request returns and every later one
  /// fails, so that a broken runner ends and the test fails instead of hanging the process.
  func abandon() {
    lock.withLock { isAbandoned = true }
    for _ in 0..<8 {
      release.signal()
      signals.endedOnItsThread.signal()
    }
  }

  /// This double does not look at a deadline: the ending must not depend on it.
  func exchange(_ request: WireRequest) throws -> WireResponse {
    let kind =
      request.arguments["end"] != nil ? "end" : request.arguments["wait"] != nil ? "parked" : "page"
    let abandoned = lock.withLock {
      seen.append(kind)
      return isAbandoned
    }
    if abandoned { throw ServiceConnectionError.unreachable("the test gave up") }
    defer { lock.withLock { returned.append(kind) } }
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
  /// How long the ending waits for the service. Where the service answers, the limit must not be
  /// able to matter.
  private static let neverMatters: TimeInterval = 3600

  private func follow(
    _ service: ParkingService, stopLimit: TimeInterval = neverMatters,
    outputClosed: @escaping @Sendable () -> Bool = { false }
  ) async -> (status: Int32, errors: String) {
    await abandoningWhenCancelled(service) {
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
            stopSignals: service.signals, stopLimit: stopLimit))
        let status = runner.run(
          ["--store", "/tmp/cl-store", "--token-file", file.path, "events", "--json", "--follow"])
        return (status, errors.text)
      }
    }
  }

  private func abandoningWhenCancelled<Value: Sendable>(
    _ service: ParkingService, _ work: () async -> Value
  ) async -> Value {
    await withTaskCancellationHandler(operation: work, onCancel: { service.abandon() })
  }

  /// The signal the run asked to end by, awaited as an event; nil only for a cancelled test.
  private func ending(of service: ParkingService) async -> Int32? {
    await abandoningWhenCancelled(service) {
      var endings = service.signals.endings.makeAsyncIterator()
      return await endings.next()
    }
  }

  @Test(.timeLimit(.minutes(10)))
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

  @Test(.timeLimit(.minutes(10)))
  func test_aSignalDuringTheFirstRequest_givesThePlaceBack() async {
    let service = ParkingService(signals: FakeStopSignals(), answersEnd: true)
    service.signalsDuringHistory = true
    service.parks = false

    let running = Task { await follow(service) }
    let ended = await ending(of: service)
    service.release.signal()
    let outcome = await running.value

    #expect(ended == SIGTERM, "the first request is watched: \(service.requests)")
    #expect(outcome.status == 128 + SIGTERM, "\(outcome.errors)")
    #expect(service.requests.prefix(2) == ["page", "end"], "\(service.requests)")
  }

  @Test(.timeLimit(.minutes(10)))
  func test_aServiceThatDoesNotAnswer_doesNotHoldTheEnding() async {
    let service = ParkingService(signals: FakeStopSignals(), answersEnd: false)
    // The one test where the limit is what ends the run.
    let running = Task { await follow(service, stopLimit: 0.5) }

    let ended = await ending(of: service)
    service.release.signal()
    service.release.signal()
    let outcome = await running.value

    #expect(ended == SIGTERM, "the run asked to end: \(outcome.errors)")
    let returned = service.returnedAtEnding ?? ["the ending was not seen"]
    #expect(
      !returned.contains("parked") && !returned.contains("end"),
      "it ended with neither request answered: \(returned)")
    #expect(service.signals.ended == [SIGTERM], "by that signal")
    #expect(outcome.errors.contains("was not given back"), "and says so: \(outcome.errors)")
  }
}

extension EventsStopTests {
  @Test(.timeLimit(.minutes(10)))
  func test_aRefusedEnd_isSaid() async {
    let service = ParkingService(signals: FakeStopSignals(), answersEnd: true)
    service.refusal = "no such credential"

    let outcome = await follow(service)

    #expect(outcome.errors.contains("no such credential"), "\(outcome.errors)")
  }

  /// Ctrl-C reaches the reader of the pipe too: the run sees its output closed while it stops.
  @Test(.timeLimit(.minutes(10)))
  func test_aSignalThatClosesTheReaderToo_stillEndsByTheSignal() async {
    let signals = FakeStopSignals()
    let service = ParkingService(signals: signals, answersEnd: true)
    service.parks = false

    let outcome = await follow(service) {
      guard service.requests.contains("parked") else { return false }
      signals.send(SIGINT)
      signals.endedOnItsThread.wait()
      return true
    }

    #expect(outcome.status == 128 + SIGINT, "\(outcome.errors)")
    #expect(signals.ended == [SIGINT], "by that signal")
  }
}
