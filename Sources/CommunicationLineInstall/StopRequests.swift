import Darwin
import Foundation

/// A request from outside to stop a run. A run asks between two requests to the service and never
/// inside one, so every request it sent has its answer before anything is undone.
public protocol StopRequests {
  /// The name of the first signal that asked the run to stop, nil while none has.
  func pending() throws -> String?
}

/// For a run that creates nothing: every signal keeps its default.
public struct NoStopRequests: StopRequests {
  public init() {}

  public func pending() throws -> String? { nil }
}

public struct StopRequestsError: Error, Equatable, CustomStringConvertible {
  public let call: String
  public let code: Int32

  public var description: String {
    "cannot watch for signals: \(call): \(String(cString: strerror(code)))"
  }
}

/// SIGINT, SIGTERM and SIGHUP as stop requests, for as long as the object lives. The signals are
/// ignored as far as their default goes, and a kernel queue keeps them until they are asked for:
/// no handler and no second thread, and a signal sent to the process is in the queue at once.
/// A signal that was ignored before, as `nohup` leaves SIGHUP, asks for nothing.
public final class SignalStopRequests: StopRequests {
  private static let names = [SIGINT: "SIGINT", SIGTERM: "SIGTERM", SIGHUP: "SIGHUP"]

  private let queue: Int32
  private let heeded: Set<Int32>
  private var first: String?

  public init() throws {
    let queue = kqueue()
    guard queue >= 0 else { throw StopRequestsError(call: "kqueue", code: errno) }
    var changes = Self.names.keys.map {
      Darwin.kevent(
        ident: UInt($0), filter: Int16(EVFILT_SIGNAL), flags: UInt16(EV_ADD), fflags: 0, data: 0,
        udata: nil)
    }
    // Registered before the signals are ignored: none can fall between the two.
    guard kevent(queue, &changes, Int32(changes.count), nil, 0, nil) == 0 else {
      let code = errno
      close(queue)
      throw StopRequestsError(call: "kevent", code: code)
    }
    self.queue = queue
    heeded = Set(Self.names.keys).subtracting(
      IgnoredSignals.shared.ignore(Array(Self.names.keys)))
  }

  deinit {
    IgnoredSignals.shared.restore()
    close(queue)
  }

  public func pending() throws -> String? {
    var event = Darwin.kevent()
    var now = timespec()
    while first == nil {
      let count = kevent(queue, nil, 0, &event, 1, &now)
      guard count >= 0 else { throw StopRequestsError(call: "kevent", code: errno) }
      guard count == 1 else { break }
      let number = Int32(event.ident)
      if heeded.contains(number) { first = Self.names[number] }
    }
    return first
  }
}

/// The disposition of a signal belongs to the process, so the watchers of one process share it: the
/// first one saves what was there and the last one puts it back.
private final class IgnoredSignals: @unchecked Sendable {
  static let shared = IgnoredSignals()

  private let lock = NSLock()
  private var watchers = 0
  private var saved: [(number: Int32, handler: sig_t?)] = []
  private var ignoredBefore: [Int32] = []

  /// Ignores the signals and returns those that were ignored before the first watcher came.
  func ignore(_ numbers: [Int32]) -> [Int32] {
    lock.withLock {
      watchers += 1
      guard watchers == 1 else { return ignoredBefore }
      // Compared as each one is returned: the same comparison over the array of saved values
      // found none, which the test of an ignored signal shows.
      let ignored = unsafeBitCast(SIG_IGN, to: Int.self)
      for number in numbers {
        let previous = signal(number, SIG_IGN)
        saved.append((number, previous))
        if unsafeBitCast(previous, to: Int.self) == ignored { ignoredBefore.append(number) }
      }
      return ignoredBefore
    }
  }

  func restore() {
    lock.withLock {
      watchers -= 1
      guard watchers == 0 else { return }
      for entry in saved { _ = signal(entry.number, entry.handler) }
      saved = []
      ignoredBefore = []
    }
  }
}
