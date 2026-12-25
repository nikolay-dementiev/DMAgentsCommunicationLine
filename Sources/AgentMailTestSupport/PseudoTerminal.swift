import Foundation

/// A pseudo-terminal pair for tests: the code under test gets the slave side as a real terminal,
/// the test types and reads on the master side. The production terminal check is not changed to
/// make this work.
public final class PseudoTerminal: @unchecked Sendable {
  public let master: Int32
  public let slave: Int32
  public let slavePath: String

  public init() throws {
    let master = posix_openpt(O_RDWR | O_NOCTTY)
    guard master >= 0, grantpt(master) == 0, unlockpt(master) == 0, let name = ptsname(master)
    else { throw PseudoTerminalError.cannotOpen(errno) }
    let path = String(cString: name)
    let slave = open(path, O_RDWR | O_NOCTTY)
    guard slave >= 0 else { throw PseudoTerminalError.cannotOpen(errno) }
    self.master = master
    self.slave = slave
    self.slavePath = path
  }

  deinit {
    close(master)
    close(slave)
  }

  public func type(_ text: String) {
    let bytes = Array(text.utf8)
    _ = bytes.withUnsafeBufferPointer { write(master, $0.baseAddress, $0.count) }
  }

  /// Everything the terminal printed so far, waiting up to `seconds` for the first byte.
  public func printed(waitingUpTo seconds: Double = hangGuard) -> String {
    var collected = Data()
    var descriptor = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
    var timeout = Int32(seconds * 1000)
    while poll(&descriptor, 1, timeout) > 0 {
      var buffer = [UInt8](repeating: 0, count: 4096)
      let count = read(master, &buffer, buffer.count)
      if count <= 0 { break }
      collected.append(buffer, count: count)
      timeout = 50
    }
    return String(decoding: collected, as: UTF8.self)
  }

  /// Closes the slave side so that the master sees the end of the conversation.
  public func hangUp() { close(slave) }
}

public enum PseudoTerminalError: Error {
  case cannotOpen(Int32)
}
