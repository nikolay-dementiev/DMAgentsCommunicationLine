import Darwin
import Foundation

/// Files that only this account reads: a folder of mode 0700, files of mode 0600, each replaced in
/// one step, never through a link.
enum PrivateFiles {
  /// Creates the folder when it is missing and protects it. What is there and is no folder, also
  /// a link to one, is refused.
  static func makeFolder(_ folder: String) throws {
    if mkdir(folder, 0o700) != 0, errno != EEXIST {
      throw StartFileError("create", folder, errno)
    }
    var status = stat()
    guard lstat(folder, &status) == 0 else { throw StartFileError("check", folder, errno) }
    guard status.st_mode & S_IFMT == S_IFDIR else {
      throw StartFileError("use as a folder", folder, ENOTDIR)
    }
    guard chmod(folder, 0o700) == 0 else { throw StartFileError("protect", folder, errno) }
  }

  /// Written beside the file and moved over it, so that a reader sees the old or the new. Two
  /// writers of one name need two different temporary names.
  static func replace(
    _ name: String, in folder: String, with data: Data, temporarySuffix: String = ".new"
  ) throws {
    let path = folder + "/" + name
    let temporary = path + temporarySuffix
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
    try synchronise(folder)
  }

  /// A file that is not there is removed already.
  static func remove(_ name: String, in folder: String) throws {
    let path = folder + "/" + name
    if unlink(path) != 0, errno != ENOENT { throw StartFileError("remove", path, errno) }
    try synchronise(folder)
  }

  static func synchronise(_ folder: String) throws {
    let descriptor = Darwin.open(folder, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard descriptor >= 0 else { throw StartFileError("open", folder, errno) }
    defer { close(descriptor) }
    guard fsync(descriptor) == 0 else { throw StartFileError("write", folder, errno) }
  }
}
