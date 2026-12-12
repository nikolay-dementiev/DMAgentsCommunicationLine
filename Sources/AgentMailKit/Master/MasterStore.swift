import AgentMailAdapters
import AgentMailApplication
import Foundation

/// A failure of a kit operation, with a code that scripts and `flips.log` can test.
public struct KitFailure: Error, CustomStringConvertible, Equatable {
  public let code: String
  public let message: String

  public init(code: String, message: String) {
    self.code = code
    self.message = message
  }

  public var description: String { "\(code): \(message)" }
}

/// Replaces the master file. A seam so that a test can inject a write that goes wrong.
public protocol MasterWriter: Sendable {
  func replace(master path: String, with data: Data) throws
}

/// Writes a temporary file, syncs it, renames it over the master, syncs the folder. A reader sees
/// the old document or the new one, never a mixture. `pauseBetweenSteps` lets a test widen the
/// window between the steps.
public struct AtomicMasterWriter: MasterWriter {
  private let pause: @Sendable () -> Void

  public init(pauseBetweenSteps: @escaping @Sendable () -> Void = {}) {
    pause = pauseBetweenSteps
  }

  public func replace(master path: String, with data: Data) throws {
    let directory = (path as NSString).deletingLastPathComponent
    let temporary = "\(directory)/.agents_settings.\(getpid()).\(UUID().uuidString.prefix(8)).tmp"
    let descriptor: Int32
    do {
      descriptor = try NoFollow.open(temporary, flags: O_WRONLY | O_CREAT | O_EXCL)
    } catch {
      throw KitFailure(code: "write_failed", message: "\(error)")
    }
    var problem: String?
    let written = data.withUnsafeBytes { buffer -> Int in
      var done = 0
      while done < buffer.count, let base = buffer.baseAddress {
        let count = write(descriptor, base + done, buffer.count - done)
        if count < 0 { return -1 }
        done += count
      }
      return done
    }
    if written < 0 { problem = "write failed (errno \(errno))" }
    if problem == nil, fsync(descriptor) != 0 { problem = "fsync failed (errno \(errno))" }
    close(descriptor)
    pause()
    if problem == nil, rename(temporary, path) != 0 { problem = "rename failed (errno \(errno))" }
    if let problem {
      unlink(temporary)
      throw KitFailure(code: "write_failed", message: "\(path): \(problem)")
    }
    pause()
    let folder = open(directory, O_RDONLY)
    if folder >= 0 {
      fsync(folder)
      close(folder)
    }
  }
}

/// One line of `flips.log`.
public struct FlipEntry: Sendable {
  public let tool: String
  public let agent: String?
  public let family: String?
  public let from: String
  public let to: String

  public init(tool: String, agent: String?, family: String?, from: String, to: String) {
    self.tool = tool
    self.agent = agent
    self.family = family
    self.from = from
    self.to = to
  }
}

/// Changes the master file: every change keeps the previous version in `history/`, is read back
/// through the caller's check, is undone when the check fails, and is logged.
public struct MasterStore: Sendable {
  public static let masterName = "agents_settings.json"

  private let directory: String
  private let writer: any MasterWriter
  private let clock: any WallClock

  public init(directory: String, writer: any MasterWriter, clock: any WallClock) {
    self.directory = directory
    self.writer = writer
    self.clock = clock
  }

  /// The master as it is on disk now; `nil` when it cannot be read.
  func currentBytes() -> Data? {
    do {
      return try NoFollow.readData(masterPath)
    } catch {
      return nil
    }
  }

  public var masterPath: String { "\(directory)/\(Self.masterName)" }

  public func load() throws -> (file: MasterFile, data: Data) {
    var info = stat()
    if lstat(masterPath, &info) == 0 {
      guard info.st_uid == getuid(), info.st_mode & 0o022 == 0 else {
        throw KitFailure(
          code: "master_untrusted",
          message: "agents_settings.json must be owned by the caller and not writable by others")
      }
    }
    let data: Data
    do {
      data = try NoFollow.readData(masterPath)
    } catch {
      throw KitFailure(code: "master_unreadable", message: "\(error)")
    }
    do {
      return (try MasterFile.parse(data), data)
    } catch {
      throw KitFailure(code: "master_invalid", message: "\(error)")
    }
  }

  /// Writes `new` over the master. `basedOn` is the version `new` was derived from: when the
  /// master on disk is different, nothing is written (another tool or a hand edit got there
  /// first). `verify` receives the agent name and must throw when the agent's own view does not
  /// show what was meant; a throw restores the previous version, unless another writer changed
  /// the master in the meantime (`superseded`). The result is a warning when
  /// the change took effect but `flips.log` could not be written.
  @discardableResult
  public func commit(
    _ new: Data, entry: FlipEntry, basedOn: Data? = nil,
    verify: @Sendable (String) async throws -> Void
  ) async throws -> String? {
    let locked: LockedWrite
    do {
      locked = try withMasterLock { try compareAndWrite(new, basedOn: basedOn, entry: entry) }
    } catch let failure as FlockLock.Failure {
      throw KitFailure(code: "master_locked", message: "\(failure)")
    }
    let previous = locked.previous
    switch locked.outcome {
    case .changed:
      throw record(
        entry, previous: previous,
        failure: KitFailure(
          code: "master_changed",
          message: "the master changed while this tool was working; nothing was written"))
    case .invalid(let error):
      throw record(
        entry, previous: previous, failure: KitFailure(code: "master_invalid", message: "\(error)"))
    case .writeFailed(let failure):
      throw failure
    case .written:
      break
    }
    do {
      try await verify(entry.agent ?? "")
    } catch {
      let cause = asFailure(error, code: "readback_failed")
      throw rollBack(entry, previous: previous, written: locked.written, cause: cause)
    }
    do {
      try append(entry, result: "ok", failure: nil, before: previous)
      return nil
    } catch {
      return "the change took effect but flips.log was not written: \(error)"
    }
  }

  // MARK: - Steps

  private struct LockedWrite {
    enum Outcome {
      case changed
      case invalid(Error)
      /// Already undone and logged, under the same lock as the write.
      case writeFailed(KitFailure)
      case written
    }

    let previous: Data
    let outcome: Outcome
    /// What this run left on disk, read before the lock was released.
    var written: Data?
  }

  private func withMasterLock<T>(_ body: () throws -> T) throws -> T {
    try FlockLock.withLock(at: "\(directory)/master.lock", body)
  }

  /// Runs under `master.lock`, so that two tools (or a tool and a hand edit that takes the same
  /// lock) cannot both pass the comparison with the same `basedOn` and then both write.
  private func compareAndWrite(_ new: Data, basedOn: Data?, entry: FlipEntry) throws
    -> LockedWrite
  {
    let previous = try load().data
    if let basedOn, basedOn != previous {
      return LockedWrite(previous: previous, outcome: .changed)
    }
    do {
      _ = try MasterFile.parse(new)
    } catch {
      return LockedWrite(previous: previous, outcome: .invalid(error))
    }
    try keep(previous, suffix: "")
    do {
      try writer.replace(master: masterPath, with: new)
    } catch {
      let cause = asFailure(error, code: "write_failed")
      let failure = undo(entry, previous: previous, cause: cause)
      return LockedWrite(previous: previous, outcome: .writeFailed(failure))
    }
    return LockedWrite(previous: previous, outcome: .written, written: currentBytes())
  }

  /// Undoes a written change whose check failed. Only the version this run wrote is replaced: a
  /// later writer built on it, and restoring would erase what that writer committed. A master that
  /// cannot be read is left as it is (`not_undone`).
  private func rollBack(
    _ entry: FlipEntry, previous: Data, written: Data?, cause: KitFailure
  ) -> KitFailure {
    do {
      return try withMasterLock {
        // Gone, unreadable or replaced by a link: nothing shows that this run's version is still
        // the file, so nothing is renamed over it.
        guard let current = currentBytes() else {
          return record(
            entry, previous: previous,
            failure: KitFailure(
              code: "not_undone",
              message: "\(cause.description); the master cannot be read after this change, "
                + "so it was not undone: check the current master"))
        }
        guard current == written || current == previous else {
          return record(
            entry, previous: previous,
            failure: KitFailure(
              code: "superseded",
              message: "\(cause.description); another writer changed the master after this change, "
                + "so it was not undone: check the current master"))
        }
        var failure = cause
        if current != previous {
          do {
            try keep(try NoFollow.readData(masterPath), suffix: ".rejected")
          } catch {
            failure = KitFailure(
              code: cause.code,
              message: "\(cause.message); the rejected copy was not kept: \(error)")
          }
        }
        return undo(entry, previous: previous, cause: failure)
      }
    } catch {
      return record(
        entry, previous: previous,
        failure: KitFailure(
          code: "restore_failed",
          message: "\(cause.message); the previous master could not be restored: \(error)"))
    }
  }

  /// Restores `previous` and reads it back. The caller holds `master.lock`.
  private func undo(_ entry: FlipEntry, previous: Data, cause: KitFailure) -> KitFailure {
    var failure = cause
    // A master that cannot be read is the case that most needs the restore.
    let current = currentBytes()
    if current != previous {
      if current == nil {
        failure = KitFailure(
          code: cause.code, message: "\(cause.message); the master on disk was unreadable")
      }
      do {
        // The restore never goes through the writer that just misbehaved.
        try AtomicMasterWriter().replace(master: masterPath, with: previous)
        guard currentBytes() == previous else {
          throw KitFailure(code: "restore_failed", message: "the restored master reads differently")
        }
      } catch {
        failure = KitFailure(
          code: "restore_failed",
          message: "\(cause.message); the previous master could not be restored: \(error)")
      }
    }
    return record(entry, previous: previous, failure: failure)
  }

  private func record(_ entry: FlipEntry, previous: Data, failure: KitFailure) -> KitFailure {
    do {
      try append(entry, result: "failed", failure: failure, before: previous)
      return failure
    } catch {
      return KitFailure(
        code: failure.code, message: "\(failure.message); flips.log not written: \(error)")
    }
  }

  private func asFailure(_ error: Error, code: String) -> KitFailure {
    (error as? KitFailure) ?? KitFailure(code: code, message: "\(error)")
  }

  private func keep(_ data: Data, suffix: String) throws {
    let historyDirectory = "\(directory)/history"
    try FileManager.default.createDirectory(
      atPath: historyDirectory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try secureHistory(historyDirectory)
    let name = "agents_settings.\(clock.nowMs()).\(Self.sha256(data).prefix(8))\(suffix).json"
    let path = "\(historyDirectory)/\(name)"
    // A version that is already kept is never written again, so history only grows.
    if try NoFollow.exists(path) { return }
    do {
      try AtomicFile.replace(path: path, with: data)
    } catch {
      throw KitFailure(code: "history_failed", message: "\(error)")
    }
  }

  /// The history folder holds every earlier master, so it must be a real folder of the caller and
  /// owner-only. A folder that existed before with wider rights is tightened, not trusted.
  private func secureHistory(_ path: String) throws {
    var info = stat()
    guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else {
      throw KitFailure(
        code: "history_failed",
        message: "\(path) must be a real folder owned by the caller (not a link)")
    }
    if info.st_mode & 0o077 != 0, chmod(path, 0o700) != 0 {
      throw KitFailure(
        code: "history_failed",
        message: "\(path) cannot be made owner-only: \(String(cString: strerror(errno)))")
    }
    do {
      try FileTrust.check(
        path: path, kind: .directory, label: "history", callerID: getuid())
    } catch {
      throw KitFailure(code: "history_failed", message: "\(error)")
    }
  }

  private func append(
    _ entry: FlipEntry, result: String, failure: KitFailure?, before: Data
  ) throws {
    let after = currentBytes()
    try FlipsLog(directory: directory, clock: clock).append(
      entry, result: result, failure: failure, before: before, after: after)
  }

  static func sha256(_ data: Data) -> String { FlipsLog.sha256(data) }
}
