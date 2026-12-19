import AgentMailAdapters
import AgentMailApplication
import AgentMailWakeState
import Foundation

public enum BinaryChange: Equatable, Sendable {
  case same
  /// A new file stands where the program was, and it passes the same checks as an install.
  case replacedTrusted
  case replacedUntrusted
}

/// Tells whether the program this process runs has been replaced since it started.
public protocol BinaryWatch: Sendable {
  func check() -> BinaryChange
}

public struct FileBinaryWatch: BinaryWatch {
  private let path: String
  private let callerID: UInt32
  private let first: [Int64]?

  public init(path: String, callerID: UInt32 = getuid()) {
    self.path = path
    self.callerID = callerID
    first = Self.identity(path)
  }

  public func check() -> BinaryChange {
    guard let now = Self.identity(path) else { return .replacedUntrusted }
    if now == first { return .same }
    do {
      try FileTrust.check(
        path: path, kind: .regularFile, label: "mail-wake", callerID: callerID, mustExecute: true)
      return .replacedTrusted
    } catch {
      return .replacedUntrusted
    }
  }

  private static func identity(_ path: String) -> [Int64]? {
    var info = stat()
    guard lstat(path, &info) == 0 else { return nil }
    return [
      Int64(info.st_dev), Int64(info.st_ino), Int64(info.st_size),
      Int64(info.st_mtimespec.tv_sec), Int64(info.st_mtimespec.tv_nsec),
    ]
  }
}

/// The life of one `mail-wake run`: one lock for as long as it lives, a tick every interval, and
/// an orderly end when the program has been replaced by one that can be trusted.
public struct WakeRunner: Sendable {
  private let engine: WakeEngine
  private let lockPath: String
  private let watch: (any BinaryWatch)?
  private let log: WakeLog
  private let now: @Sendable () -> Date
  /// Waits; false means the run is to end.
  private let sleep: @Sendable (Duration) async -> Bool

  public init(
    engine: WakeEngine, lockPath: String, watch: (any BinaryWatch)?, log: WakeLog,
    now: @escaping @Sendable () -> Date, sleep: @escaping @Sendable (Duration) async -> Bool
  ) {
    self.engine = engine
    self.lockPath = lockPath
    self.watch = watch
    self.log = log
    self.now = now
    self.sleep = sleep
  }

  public func run() async -> Int32 {
    let lease: (any WaiterLease)?
    do {
      lease = try FlockWaiterLock(path: lockPath).acquire()
    } catch {
      log.record(category: "lock_failed", source: "run", at: now())
      return 1
    }
    // Another instance is running: that is not a failure, and the supervisor must not retry fast.
    guard let lease else { return 0 }
    defer { lease.release() }
    var warned = false
    while true {
      _ = await engine.tick(now: now())
      switch watch?.check() ?? .same {
      case .same: break
      case .replacedTrusted: return 0
      case .replacedUntrusted:
        if !warned {
          warned = true
          log.record(category: "binary_untrusted", source: "run", at: now())
        }
      }
      guard await sleep(.seconds(WakeLimits.fileInterval)) else { return 0 }
    }
  }
}
