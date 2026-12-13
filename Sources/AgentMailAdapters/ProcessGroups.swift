import Darwin
import Foundation

/// The process groups that are running now, so that an expiring program can end all of them.
public final class ProcessGroups: @unchecked Sendable {
  private let lock = NSLock()
  private var running: Set<pid_t> = []

  public init() {}

  public var isEmpty: Bool { lock.withLock { running.isEmpty } }

  /// Starts a group and records it in one step, so that `killAll` cannot fall between the two.
  func start(_ spawn: () throws -> pid_t) rethrows -> pid_t {
    try lock.withLock {
      let group = try spawn()
      running.insert(group)
      return group
    }
  }

  /// Ends what is left of the group and forgets it, in one step, so that `killAll` never signals a
  /// group whose number may have been given to another process.
  func finish(_ group: pid_t) {
    lock.withLock {
      kill(-group, SIGKILL)
      running.remove(group)
    }
  }

  public func killAll() {
    lock.withLock { for group in running { kill(-group, SIGKILL) } }
  }
}
