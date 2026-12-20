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
  /// the same run so that the service counts the command as one follower.
  func streamEvents(_ request: WireRequest, socket: String, follow: Bool) throws -> Int32 {
    let run = follow ? environment.runIdentifier() : nil
    guard case .integer(var after)? = request.arguments["after"] else {
      throw CommandFailure(.commlineFailed, "events was asked without a position")
    }
    var caughtUp = false
    var runNamed = false
    var lastLine = environment.now()
    while true {
      if environment.outputClosed() {
        // Nobody reads the lines any more: the place is given back now, not after the lease.
        if let run, runNamed { giveBack(run: run, request: request, socket: socket, after: after) }
        return CommandExitStatus.success.rawValue
      }
      var arguments = request.arguments
      arguments["after"] = .integer(after)
      // The history is read with plain requests, so that caught_up comes at once even in an empty
      // store; only the requests after it park.
      if let run, caughtUp {
        arguments["run"] = .string(run)
        arguments["wait"] = .integer(Int64(Self.eventSlice))
        runNamed = true
      }
      let page = try eventPage(
        try exchange(
          WireRequest(token: request.token, operation: request.operation, arguments: arguments),
          socket: socket))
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
  private func giveBack(run: String, request: WireRequest, socket: String, after: Int64) {
    var arguments = request.arguments
    arguments["after"] = .integer(after)
    arguments["run"] = .string(run)
    arguments["end"] = .bool(true)
    do {
      _ = try exchange(
        WireRequest(token: request.token, operation: request.operation, arguments: arguments),
        socket: socket)
    } catch {
      standardError("the place of this run could not be given back and ends by itself: \(error)\n")
    }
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
