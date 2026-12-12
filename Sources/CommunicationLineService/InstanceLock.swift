import Darwin

/// An exclusive lock on a file inside the store folder. It is held for as long as the object lives
/// and is released by the system when the process dies, so a crashed instance never blocks a new one.
final class InstanceLock {
  private var descriptor: Int32

  /// - Throws: ``ServiceHostError/alreadyRunning`` while another instance holds the lock.
  init(path: String) throws {
    // Read-only is enough for a lock, and it stays openable for a second instance in the moment
    // between the creation of the file under a strict umask and the change of its mode below.
    // Non-blocking, so that a pipe at the path is opened and then refused, not waited for.
    descriptor = open(path, O_RDONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
    guard descriptor >= 0 else {
      if errno == ELOOP { throw ServiceHostError.unexpectedFileAtLockPath(path) }
      throw ServiceHostError.system(operation: "open lock", code: errno)
    }
    // Checked before the mode is changed: a second name of another file must stay as it is.
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
      close(descriptor)
      descriptor = -1
      throw ServiceHostError.unexpectedFileAtLockPath(path)
    }
    // The mode given to open is cut by the umask, and a strict one leaves a file that the next
    // instance cannot open; the lock file's mode is set explicitly instead.
    guard fchmod(descriptor, 0o600) == 0 else {
      let code = errno
      close(descriptor)
      descriptor = -1
      throw ServiceHostError.system(operation: "chmod lock", code: code)
    }
    guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
      let code = errno
      close(descriptor)
      descriptor = -1
      if code == EWOULDBLOCK { throw ServiceHostError.alreadyRunning }
      throw ServiceHostError.system(operation: "flock", code: code)
    }
  }

  func release() {
    guard descriptor >= 0 else { return }
    // An explicit unlock ends the lock for the open file description itself. A child forked at
    // this moment holds a copy of the descriptor until it execs, and a bare close would leave the
    // lock held for that long, so a restart right after a stop could be refused.
    if flock(descriptor, LOCK_UN) != 0 {
      // The close below ends the lock anyway; the report is for whoever has to explain a refused
      // restart.
      StandardErrorReporter().report(
        ServiceHostError.system(operation: "flock unlock", code: errno),
        operation: "instance lock release")
    }
    close(descriptor)
    descriptor = -1
  }

  deinit { release() }
}
