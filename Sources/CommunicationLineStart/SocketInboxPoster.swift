import CommunicationLineApplication
import CommunicationLineDomain
import Darwin
import Foundation

/// Posts into the socket of a client session. The socket never answers, so all that is known is
/// what was written. The token of the socket is not used.
public struct SocketInboxPoster: InboxPosting {
  public typealias Write = @Sendable (Int32, UnsafeRawPointer, Int) -> Int

  private let processes: any ProcessInspecting
  private let userID: uid_t
  private let patience: TimeInterval
  private let write: Write

  public init(
    processes: any ProcessInspecting, userID: uid_t = geteuid(), patience: TimeInterval = 2,
    write: @escaping Write = { Darwin.write($0, $1, $2) }
  ) {
    self.processes = processes
    self.userID = userID
    self.patience = patience
    self.write = write
  }

  public func post(
    _ line: Data, to path: String, expecting process: ClientProcess
  ) -> PostOutcome {
    var status = stat()
    guard lstat(path, &status) == 0 else { return .notPosted(reason: "no_socket") }
    guard status.st_mode & S_IFMT == S_IFSOCK, status.st_uid == userID, status.st_mode & 0o077 == 0
    else { return .notPosted(reason: "unsafe_socket") }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let name = Array(path.utf8)
    guard name.count < MemoryLayout.size(ofValue: address.sun_path) else {
      return .notPosted(reason: "no_socket")
    }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: name) }
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { return .notPosted(reason: "no_connection") }
    defer { close(descriptor) }
    // A gone reader is an error of the write, not a signal that ends the program.
    var one: Int32 = 1
    guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0,
      fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0,
      setsockopt(
        descriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0
    else { return .notPosted(reason: "no_connection") }
    let deadline = Date().addingTimeInterval(patience)
    guard connected(descriptor, to: &address, until: deadline) else {
      return .notPosted(reason: "no_connection")
    }
    guard isAtTheOtherEnd(process, of: descriptor) else {
      return .notPosted(reason: "other_process")
    }
    return send(line, on: descriptor, until: deadline)
  }

  private func connected(
    _ descriptor: Int32, to address: inout sockaddr_un, until deadline: Date
  ) -> Bool {
    let result = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    if result == 0 { return true }
    guard errno == EINPROGRESS, writable(descriptor, until: deadline) else { return false }
    var failure: Int32 = 0
    var size = socklen_t(MemoryLayout<Int32>.size)
    return getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &failure, &size) == 0 && failure == 0
  }

  /// The id alone is used again once its process is gone, so the start time is compared too.
  private func isAtTheOtherEnd(_ process: ClientProcess, of descriptor: Int32) -> Bool {
    var peer: pid_t = 0
    var size = socklen_t(MemoryLayout<pid_t>.size)
    guard getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERPID, &peer, &size) == 0, peer == process.id
    else { return false }
    do {
      return try processes.isRunning(process)
    } catch {
      return false
    }
  }

  /// Nothing out is `notPosted`. From the first byte on it is not known what the session has.
  private func send(_ line: Data, on descriptor: Int32, until deadline: Date) -> PostOutcome {
    var sent = 0
    let complete = line.withUnsafeBytes { bytes -> Bool in
      guard let base = bytes.baseAddress else { return false }
      while sent < bytes.count {
        guard writable(descriptor, until: deadline) else { return false }
        let count = write(descriptor, base + sent, bytes.count - sent)
        if count > 0 {
          sent += count
        } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
          return false
        }
      }
      return true
    }
    if complete { return .posted }
    return sent == 0 ? .notPosted(reason: "write_failed") : .notKnown
  }

  private func writable(_ descriptor: Int32, until deadline: Date) -> Bool {
    while true {
      let left = deadline.timeIntervalSinceNow
      guard left > 0 else { return false }
      var watched = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
      let ready = poll(&watched, 1, Int32((left * 1000).rounded(.up)))
      // A hang-up counts as writable: the write then says what happened.
      if ready > 0 { return true }
      if ready == 0 || errno != EINTR { return false }
    }
  }
}
