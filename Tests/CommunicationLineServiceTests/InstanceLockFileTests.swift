import CommunicationLineService
import Foundation
import Testing

/// The lock file of a store is the service's own file; nothing else may stand in for it.
@Suite struct InstanceLockFileTests {
  private let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("il-\(UUID().uuidString.prefix(8))", isDirectory: true)

  @Test func anotherFileAtTheSocketPathIsNamedInWords() throws {
    let store = root.appendingPathComponent("s", isDirectory: true)
    try FileManager.default.createDirectory(
      at: store, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let first = try ServiceHost.start(storeFolder: store)
    let socket = first.socketPath
    first.stop()
    try? FileManager.default.removeItem(atPath: socket)
    #expect(FileManager.default.createFile(atPath: socket, contents: Data()), "a plain file")

    var printed: [String] = []
    _ = ServiceCommand.start(arguments: [store.path]) { printed.append($0) }

    #expect(
      printed == [
        "commline-service: cannot start: \(socket) is not a socket of this user. Move it away and "
          + "start again."
      ], "said in words: \(printed)")
  }

  @Test func theOtherRefusalsOfAStartAreSentencesToo() {
    #expect(
      "\(ServiceHostError.system(operation: "bind", code: EACCES))"
        == "bind failed: Permission denied (errno 13)", "the operation and the reason")
    #expect(
      "\(ServiceHostError.alreadyRunning)" == "another instance is already running on this store",
      "the same words as the command prints")
    #expect(
      "\(ServiceHostError.connectionLimitDoesNotFit(configured: 64, usable: 8, openFileLimit: 40))"
        == "limits.connections is 64, but the open-file limit of 40 leaves room for 8",
      "with numbers")
  }

  @Test(arguments: ["a link", "a second name of another file", "a pipe"])
  func somethingElseAtTheLockPathIsRefused(planted: String) throws {
    let store = root.appendingPathComponent("s", isDirectory: true)
    try FileManager.default.createDirectory(
      at: store, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let other = root.appendingPathComponent("other").path
    #expect(FileManager.default.createFile(atPath: other, contents: Data()), "another file")
    #expect(chmod(other, 0o644) == 0, "with its own mode")
    let lock = store.appendingPathComponent(ServiceHost.lockName).path
    switch planted {
    case "a link": #expect(symlink(other, lock) == 0, "planted")
    case "a pipe": #expect(mkfifo(lock, 0o600) == 0, "planted")
    default: #expect(link(other, lock) == 0, "planted")
    }

    let rescue = Rescue(pipe: lock)
    var printed: [String] = []
    let outcome = ServiceCommand.start(arguments: [store.path]) { printed.append($0) }
    #expect(!rescue.finish(), "the start returned without waiting for a writer of the pipe")

    #expect(outcome.exitStatus == ServiceCommand.failureStatus, "the service did not start")
    #expect(
      printed == [
        "commline-service: cannot start: \(lock) cannot be the lock file: it is not a plain file "
          + "with one name. Move it away and start again."
      ], "said in words: \(printed)")

    let mode = try FileManager.default.attributesOfItem(atPath: other)[.posixPermissions] as? Int
    #expect(mode == 0o644, "the other file is not touched")
  }
}

/// Gives a pipe a writer when a start waits for one, so that a regression fails instead of hanging.
private final class Rescue: @unchecked Sendable {
  private let lock = NSLock()
  private var finished = false
  private var needed = false
  private let queue = DispatchQueue(label: "lock-pipe-rescue")

  init(pipe: String) { watch(pipe, after: .seconds(10)) }

  private func watch(_ pipe: String, after delay: DispatchTimeInterval) {
    queue.asyncAfter(deadline: .now() + delay) { [self] in
      if lock.withLock({ finished }) { return }
      var info = stat()
      guard lstat(pipe, &info) == 0, info.st_mode & S_IFMT == S_IFIFO else { return }
      let writer = open(pipe, O_WRONLY | O_NONBLOCK)
      guard writer >= 0 else { return watch(pipe, after: .milliseconds(100)) }
      lock.withLock { needed = true }
      close(writer)
    }
  }

  /// Ends the watch. `true` when a reader had to be woken.
  func finish() -> Bool {
    lock.withLock {
      finished = true
      return needed
    }
  }
}
