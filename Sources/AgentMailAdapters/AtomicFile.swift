import Foundation

/// Writes a file so that a reader sees the old or the new content, never a mixture.
public enum AtomicFile {
  public struct WriteFailure: Error, CustomStringConvertible {
    public let description: String
  }

  public static func replace(path: String, with data: Data, mode: mode_t = 0o600) throws {
    let directory = (path as NSString).deletingLastPathComponent
    try FileManager.default.createDirectory(
      atPath: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    // A name that is unique per call: a leftover from a killed run, or a second writer in this
    // process, must not make every later write of the same file fail with EEXIST.
    let unique = "\(getpid()).\(UUID().uuidString.prefix(8))"
    let temporary = "\(directory)/.\((path as NSString).lastPathComponent).\(unique).tmp"
    let descriptor = open(temporary, O_WRONLY | O_CREAT | O_TRUNC | O_EXCL | O_NOFOLLOW, mode)
    guard descriptor >= 0 else {
      throw WriteFailure(description: "cannot create \(temporary): errno \(errno)")
    }
    var target = stat()
    if lstat(path, &target) == 0, target.st_mode & S_IFMT == S_IFLNK {
      close(descriptor)
      unlink(temporary)
      throw WriteFailure(description: "\(path) is a symbolic link")
    }
    var failure: String?
    // The umask cuts the mode given to open; the file is published with the mode that was meant.
    if fchmod(descriptor, mode) != 0 { failure = "chmod failed: errno \(errno)" }
    let written = data.withUnsafeBytes { buffer -> Int in
      guard let base = buffer.baseAddress else { return 0 }
      var done = 0
      while done < buffer.count {
        let n = write(descriptor, base + done, buffer.count - done)
        if n < 0 { return -1 }
        done += n
      }
      return done
    }
    if written < 0 { failure = "write failed: errno \(errno)" }
    if failure == nil, fsync(descriptor) != 0 { failure = "fsync failed: errno \(errno)" }
    close(descriptor)
    if failure == nil, rename(temporary, path) != 0 { failure = "rename failed: errno \(errno)" }
    if let failure {
      unlink(temporary)
      throw WriteFailure(description: "\(path): \(failure)")
    }
  }
}

/// Opens and reads files without following a link in the last component: a link planted where a
/// state file, a mailbox, a cursor or a lock belongs must not redirect a read or a write.
public enum NoFollow {
  public struct Refusal: Error, CustomStringConvertible {
    public let description: String
  }

  /// A file that this call creates gets `mode` whatever the umask is.
  public static func open(_ path: String, flags: Int32, mode: mode_t = 0o600) throws -> Int32 {
    if flags & O_CREAT != 0, let created = try create(path, flags: flags, mode: mode) {
      return created
    }
    let descriptor = Foundation.open(path, flags | O_NOFOLLOW | O_CLOEXEC, mode)
    guard descriptor >= 0 else {
      let reason = errno == ELOOP ? "is a symbolic link" : "cannot be opened (errno \(errno))"
      throw Refusal(description: "\(path) \(reason)")
    }
    return descriptor
  }

  /// `nil` when the file is there already or cannot be made: the plain open then answers.
  private static func create(_ path: String, flags: Int32, mode: mode_t) throws -> Int32? {
    let descriptor = Foundation.open(path, flags | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
    guard descriptor >= 0 else { return nil }
    guard fchmod(descriptor, mode) == 0 else {
      let code = errno
      close(descriptor)
      throw Refusal(description: "\(path) cannot be given its mode (errno \(code))")
    }
    return descriptor
  }

  /// Reads a regular file only: a pipe or a device planted there would be waited for.
  public static func readData(_ path: String) throws -> Data {
    let descriptor = try open(path, flags: O_RDONLY | O_NONBLOCK)
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
      throw Refusal(description: "\(path) is not a regular file")
    }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 65_536)
    while true {
      let count = read(descriptor, &buffer, buffer.count)
      if count < 0 { throw Refusal(description: "\(path) cannot be read (errno \(errno))") }
      if count == 0 { return data }
      data.append(buffer, count: count)
    }
  }

  public static func readString(_ path: String) throws -> String {
    let data = try readData(path)
    guard let text = String(data: data, encoding: .utf8) else {
      throw Refusal(description: "\(path) is not UTF-8 text")
    }
    return text
  }

  /// `exists` that does not look through a link: a dangling or live link counts as present, so the
  /// read that follows refuses it instead of treating it as an empty file. Only "no such file"
  /// means absent; a path that cannot be examined is a failure, never an empty file.
  public static func exists(_ path: String) throws -> Bool {
    var info = stat()
    if lstat(path, &info) == 0 { return true }
    guard errno == ENOENT else {
      throw Refusal(description: "\(path) cannot be examined (errno \(errno))")
    }
    return false
  }
}
