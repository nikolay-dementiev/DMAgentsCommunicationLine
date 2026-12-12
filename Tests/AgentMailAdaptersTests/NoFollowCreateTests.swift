import AgentMailAdapters
import AgentMailTestSupport
import Foundation
import Testing

/// What a second thread saw of the file that is being created.
private final class Watch: @unchecked Sendable {
  private let lock = NSLock()
  private var path = ""
  private var done = false
  private var wrong: [mode_t] = []

  func next(_ path: String) { lock.withLock { self.path = path } }
  func stop() { lock.withLock { done = true } }
  var seen: [mode_t] { lock.withLock { wrong } }

  func run(expecting mode: mode_t) {
    Thread.detachNewThread { [self] in
      while true {
        let (current, finished) = lock.withLock { (path, done) }
        if finished { return }
        var info = stat()
        if lstat(current, &info) == 0, info.st_mode & 0o777 != mode {
          lock.withLock { wrong.append(info.st_mode & 0o777) }
        }
      }
    }
  }
}

@Suite struct NoFollowCreateTests {
  /// A mode that any umask with a bit set cuts, so that a file shown before its mode is set is
  /// told from a finished one.
  private let mode: mode_t = 0o666

  @Test func aCreatedFileIsNeverSeenWithoutItsMode() throws {
    let folder = TemporaryFolder()
    let probe = folder.file("probe")
    close(Foundation.open(probe, O_WRONLY | O_CREAT, mode))
    var info = stat()
    try #require(lstat(probe, &info) == 0 && info.st_mode & 0o777 != mode, "the umask cuts it")
    let watch = Watch()
    watch.run(expecting: mode)
    defer { watch.stop() }

    for index in 0..<3000 {
      let path = folder.file("lock-\(index)")
      watch.next(path)
      close(try NoFollow.open(path, flags: O_RDWR | O_CREAT, mode: mode))
    }

    #expect(watch.seen.isEmpty, "seen \(watch.seen.count) times with the umask mode")
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    #expect(names.count == 3001, "nothing but the files is left: \(names.count)")
  }
}
