import Darwin
import Foundation

/// The signals that ask a run to stop, and the ending they stand for.
public protocol StopSignals: Sendable {
  /// Keeps SIGINT, SIGTERM and SIGHUP from ending the process, and calls `stop` with the first one
  /// that arrives, on a thread of its own. A signal that was ignored before stays ignored.
  func watch(_ stop: @escaping @Sendable (Int32) -> Void)

  /// Ends the process by `signal`, as it would have ended without the watch.
  func end(by signal: Int32)
}

/// For a run that is not to be stopped in any special way: every signal keeps its default.
public struct NoStopSignals: StopSignals {
  public init() {}

  public func watch(_ stop: @escaping @Sendable (Int32) -> Void) {}

  public func end(by signal: Int32) {}
}

/// The signals of this process.
public final class ProcessStopSignals: StopSignals, @unchecked Sendable {
  private let lock = NSLock()
  private var sources: [any DispatchSourceSignal] = []
  private var called = false

  public init() {}

  public func watch(_ stop: @escaping @Sendable (Int32) -> Void) {
    lock.withLock {
      for number in [SIGINT, SIGTERM, SIGHUP] {
        var before = sigaction()
        _ = sigaction(number, nil, &before)
        // `nohup` leaves SIGHUP ignored; such a signal asks for nothing.
        guard
          unsafeBitCast(before.__sigaction_u.__sa_handler, to: Int.self)
            != unsafeBitCast(SIG_IGN, to: Int.self)
        else { continue }
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler { [self] in
          let first = lock.withLock {
            defer { called = true }
            return !called
          }
          if first { stop(number) }
        }
        let registered = DispatchSemaphore(value: 0)
        source.setRegistrationHandler { registered.signal() }
        source.resume()
        // Ignored only once the source sees it: until then the default ends the process, as before.
        registered.wait()
        _ = signal(number, SIG_IGN)
        sources.append(source)
      }
    }
  }

  public func end(by number: Int32) {
    _ = signal(number, SIG_DFL)
    // To the process, not to this thread: a thread of a dispatch queue blocks the signal.
    kill(getpid(), number)
    // Delivery may come a moment later; the status of a shell is the last resort.
    Thread.sleep(forTimeInterval: 1)
    _exit(128 + number)
  }
}
