import CommunicationLineWire
import Foundation

extension CommandRunner {
  /// How long one request may park at the service. A shorter slice than the service allows lets
  /// the command notice a closed pipe and a quiet stream within seconds.
  private static let eventSlice = 10

  /// How long the stream may stay silent before `caught_up` is printed again.
  private static let quietLimit: TimeInterval = 30

  /// `events --json`: a loop of ordinary requests that prints one JSON line per event. Without
  /// `--follow` it ends at the head of the history; with it, the loop goes on, each request naming
  /// the same run so that the service counts the command as one follower from its first request.
  func streamEvents(_ request: WireRequest, socket: String, follow: Bool) throws -> Int32 {
    let run = follow ? environment.runIdentifier() : nil
    guard case .integer(var after)? = request.arguments["after"] else {
      throw CommandFailure(.commlineFailed, "events was asked without a position")
    }
    // The service answered this run once, so a place is its own until it is given back.
    var held = false
    do {
      return try stream(request, socket: socket, run: run, after: &after, held: &held)
    } catch {
      // Every way out gives the place back, not only a signal or a closed reader.
      if let run, held, Self.canBeAsked(after: error) {
        giveBack(run: run, request: request, socket: socket, after: after)
      }
      throw error
    }
  }

  /// A service that is gone holds no place, and one that refuses the token refuses the end too:
  /// asking would only add a second complaint before the error.
  private static func canBeAsked(after error: any Error) -> Bool {
    switch (error as? CommandFailure)?.code {
    case .cli(.serviceUnreachable)?: return false
    case .wire(let code)?: return code.errorClass != .authentication
    default: return true
    }
  }

  private func stream(
    _ request: WireRequest, socket: String, run: String?, after: inout Int64, held: inout Bool
  ) throws -> Int32 {
    let follow = run != nil
    var caughtUp = false
    var runNamed = false
    var lastLine = environment.now()
    let stop = FollowStop()
    while true {
      if environment.outputClosed() {
        // The signal that stops the run may have closed the reader as well.
        if stop.isAsked { return stop.awaitTheEnd() }
        // Nobody reads the lines any more: the place is given back now, not after the lease.
        if let run, runNamed { giveBack(run: run, request: request, socket: socket, after: after) }
        return CommandExitStatus.success.rawValue
      }
      var arguments = request.arguments
      arguments["after"] = .integer(after)
      if let run {
        // The first request takes the place, so a run past the limit prints nothing and
        // caught_up says that the run is following.
        arguments["run"] = .string(run)
        // The history is read without a wait, so that caught_up comes at once even in an empty
        // store; only the requests after it park.
        if caughtUp { arguments["wait"] = .integer(Int64(Self.eventSlice)) }
        if !runNamed { watchForStop(stop, run: run, request: request, socket: socket) }
        runNamed = true
      }
      let asked = WireRequest(
        token: request.token, operation: request.operation, arguments: arguments)
      let answer: WireValue?
      do {
        answer = try stop.send(after: after) { try exchange(asked, socket: socket) }
      } catch {
        // A request that fails while the signal ends the run is no failure of its own.
        if stop.isAsked { return stop.awaitTheEnd() }
        throw error
      }
      guard let answer, !stop.isAsked else { return stop.awaitTheEnd() }
      held = true
      let page = try eventPage(answer)
      guard page.through >= after else {
        throw CommandFailure(
          .invalidResponse, "the service answered a position below the one asked for")
      }
      var printed = false
      for event in page.events {
        try emit(event)
        printed = true
      }
      let atHead = page.through >= page.head
      if !atHead && page.through == after {
        throw CommandFailure(
          .invalidResponse, "the service did not move the position and is not at the end")
      }
      if atHead, !caughtUp || (follow && !printed && quiet(since: lastLine)) {
        try emit(["type": .string("caught_up"), "position": .integer(page.through)])
        caughtUp = true
        printed = true
      }
      if printed { lastLine = environment.now() }
      if !follow && atHead { return CommandExitStatus.success.rawValue }
      after = page.through
    }
  }

  /// Tells the service that the run asks for no more events. It is best effort: when it fails the
  /// place frees itself a lease time after the last request, and the command says so.
  private func giveBack(
    run: String, request: WireRequest, socket: String, after: Int64, deadline: Date? = nil
  ) {
    var arguments = request.arguments
    arguments["after"] = .integer(after)
    arguments["run"] = .string(run)
    arguments["end"] = .bool(true)
    do {
      let end = WireRequest(
        token: request.token, operation: request.operation, arguments: arguments)
      if let deadline {
        let response = try connect(socket).exchange(end, deadline: deadline)
        if let failure = response.failure { throw CommandFailure(failure) }
      } else {
        _ = try exchange(end, socket: socket)
      }
    } catch {
      standardError("the place of this run could not be given back and ends by itself: \(error)\n")
    }
  }

  /// On a stop signal the place is given back at once, a parked request of the run included, and
  /// the process then ends by that signal. A service that does not answer holds it no longer than
  /// the limit.
  private func watchForStop(_ stop: FollowStop, run: String, request: WireRequest, socket: String) {
    let runner = UncheckedRunner(self)
    let signals = environment.stopSignals
    let limit = environment.stopLimit
    signals.watch { number in
      stop.ask()
      let done = DispatchSemaphore(value: 0)
      let deadline = Date().addingTimeInterval(limit)
      Thread.detachNewThread {
        // A request that was under way may reach the service after an end and take the place
        // again: the place is free for good once an end is sent with nothing under way.
        var state = stop.state
        while true {
          runner.value.giveBack(
            run: run, request: request, socket: socket, after: state.position, deadline: deadline)
          guard state.underWay, Date() < deadline else { break }
          Thread.sleep(forTimeInterval: 0.05)
          state = stop.state
        }
        done.signal()
      }
      if done.wait(timeout: .now() + limit) == .timedOut {
        runner.value.standardError("the place of this run was not given back and ends by itself\n")
      }
      signals.end(by: number)
      stop.finish(status: 128 + number)
    }
  }

  /// The runner on the thread of a signal. It uses the connection factory and standard error only,
  /// which both entry points make safe to call from any thread.
  private struct UncheckedRunner: @unchecked Sendable {
    let value: CommandRunner

    init(_ value: CommandRunner) { self.value = value }
  }

  private func quiet(since last: Date) -> Bool {
    environment.now().timeIntervalSince(last) >= Self.quietLimit
  }

  /// One event of a page, as a line.
  private func emit(_ event: WireValue) throws {
    guard case .object(let fields) = event else {
      throw CommandFailure(.invalidResponse, "the service listed an event that is not an object")
    }
    try emit(fields)
  }

  /// A line of the stream, with the version of the document convention.
  private func emit(_ fields: [String: WireValue]) throws {
    var line = fields
    line["version"] = .integer(1)
    do {
      standardOutput(try Renderer.json(.object(line), encode: encode))
    } catch {
      throw CommandFailure(.commlineFailed, "cannot encode a line: \(error)")
    }
  }

  private struct EventPage {
    let events: [WireValue]
    let through: Int64
    let head: Int64
  }

  private func eventPage(_ result: WireValue) throws -> EventPage {
    guard case .object(let fields) = result, case .array(let events)? = fields["events"],
      case .integer(let through)? = fields["through"], case .integer(let head)? = fields["head"]
    else {
      throw CommandFailure(
        .invalidResponse, "the service answered an event page without events, through and head")
    }
    return EventPage(events: events, through: through, head: head)
  }
}
