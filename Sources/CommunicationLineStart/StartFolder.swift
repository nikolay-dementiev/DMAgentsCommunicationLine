import CommunicationLineDomain
import CommunicationLineWire
import Darwin
import Foundation

/// The note of the one start whose line is being posted.
public protocol StartJournal {
  /// Nil when there is no note. A note that is there and cannot be read is thrown.
  func read() throws -> Int64?
  func write(_ start: Int64) throws
  func clear() throws
}

public protocol StartStateWriting {
  /// Nil states say that nothing is known about anybody.
  func write(_ states: [PrincipalID: AgentStatus]?, stopped: Bool, at: Date) throws
}

/// What the runner notes about itself: a fixed word, an agent id and a start id, and nothing else.
public protocol StartLogging {
  func note(_ category: String, agent: PrincipalID?, start: Int64?)
}

public struct StartFileError: Error, Equatable, CustomStringConvertible {
  public let description: String

  init(_ action: String, _ path: String, _ code: Int32) {
    description = "cannot \(action) \(path): \(String(cString: strerror(code)))"
  }
}

/// The files of the runner inside the store folder. Holding one of these is holding the lock: only
/// one runner works on a store.
public final class StartFolder: StartJournal, StartStateWriting, StartLogging {
  public static let name = ServiceFiles.startFolderName
  static let logLimit = 1 << 20

  private let folder: String
  private let lock: Int32
  private let complain: (String) -> Void
  private let now: () -> Date

  private init(
    folder: String, lock: Int32, now: @escaping () -> Date,
    complain: @escaping (String) -> Void
  ) {
    self.folder = folder
    self.lock = lock
    self.now = now
    self.complain = complain
  }

  /// Unlocked by name: a child process between its fork and its exec still holds the descriptor.
  deinit {
    if flock(lock, LOCK_UN) != 0 {
      complain("\(StartFileError("unlock", folder + "/lock", errno))")
    }
    close(lock)
  }

  /// Nil when another runner holds the store. `complain` takes what cannot be written to the log.
  public static func open(
    storeFolder: URL, now: @escaping () -> Date = { Date() },
    complain: @escaping (String) -> Void
  ) throws -> StartFolder? {
    let folder = storeFolder.appendingPathComponent(name, isDirectory: true).path
    if mkdir(folder, 0o700) != 0, errno != EEXIST {
      throw StartFileError("create", folder, errno)
    }
    var status = stat()
    guard lstat(folder, &status) == 0 else { throw StartFileError("check", folder, errno) }
    guard status.st_mode & S_IFMT == S_IFDIR else {
      throw StartFileError("use as a folder", folder, ENOTDIR)
    }
    guard chmod(folder, 0o700) == 0 else { throw StartFileError("protect", folder, errno) }
    let path = folder + "/lock"
    let lock = Darwin.open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard lock >= 0 else { throw StartFileError("open", path, errno) }
    guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
      let code = errno
      close(lock)
      if code == EWOULDBLOCK { return nil }
      throw StartFileError("lock", path, code)
    }
    return StartFolder(folder: folder, lock: lock, now: now, complain: complain)
  }

  // MARK: - Journal

  public func read() throws -> Int64? {
    let path = folder + "/journal"
    guard let data = try StartStateDocument.contents(of: path) else { return nil }
    guard let start = Int64(String(decoding: data, as: UTF8.self)) else {
      throw StartFileError("read", path, EFTYPE)
    }
    return start
  }

  public func write(_ start: Int64) throws {
    try replace("journal", with: Data(String(start).utf8))
  }

  public func clear() throws {
    let path = folder + "/journal"
    if unlink(path) != 0, errno != ENOENT { throw StartFileError("remove", path, errno) }
    try synchroniseFolder()
  }

  // MARK: - State

  public func write(_ states: [PrincipalID: AgentStatus]?, stopped: Bool, at: Date) throws {
    let document = StartStateDocument(states, stopped: stopped, at: at)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    try replace("state.json", with: try encoder.encode(document))
  }

  // MARK: - Log

  public func note(_ category: String, agent: PrincipalID?, start: Int64?) {
    var line = "\(Int64(now().timeIntervalSince1970 * 1000)) \(category)"
    if let agent { line += " agent=\(agent.rawValue)" }
    if let start { line += " start=\(start)" }
    let path = folder + "/start.log"
    let descriptor = Darwin.open(
      path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
    guard descriptor >= 0 else {
      complain("\(StartFileError("open", path, errno)): \(line)")
      return
    }
    defer { close(descriptor) }
    // A file with a second name, or none at all, is not the log, and it is never shortened.
    var status = stat()
    guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
      status.st_nlink == 1
    else {
      complain("\(StartFileError("use as the log", path, EFTYPE)): \(line)")
      return
    }
    if status.st_size > Self.logLimit, ftruncate(descriptor, 0) != 0 {
      complain("\(StartFileError("shorten", path, errno))")
    }
    let bytes = Array((line + "\n").utf8)
    if Darwin.write(descriptor, bytes, bytes.count) != bytes.count {
      complain("\(StartFileError("write", path, errno)): \(line)")
    }
  }

  // MARK: - Files

  /// Written beside the file and moved over it, so that a reader sees the old or the new.
  private func replace(_ name: String, with data: Data) throws {
    let path = folder + "/" + name
    let temporary = path + ".new"
    if unlink(temporary) != 0, errno != ENOENT {
      throw StartFileError("remove", temporary, errno)
    }
    let descriptor = Darwin.open(
      temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw StartFileError("create", temporary, errno) }
    defer { close(descriptor) }
    let written = data.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
    guard written == data.count, fsync(descriptor) == 0 else {
      throw StartFileError("write", temporary, errno)
    }
    guard rename(temporary, path) == 0 else { throw StartFileError("replace", path, errno) }
    try synchroniseFolder()
  }

  private func synchroniseFolder() throws {
    let descriptor = Darwin.open(folder, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard descriptor >= 0 else { throw StartFileError("open", folder, errno) }
    defer { close(descriptor) }
    guard fsync(descriptor) == 0 else { throw StartFileError("write", folder, errno) }
  }
}
