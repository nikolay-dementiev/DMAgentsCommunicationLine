import Foundation

/// Runs a child process on a thread of its own and returns what it wrote to `out`. Waiting on a
/// child blocks a thread, and a thread of the shared concurrency pool must not be that one: the
/// pool serves the timers of every test in the process.
enum OffPool {
  static func read(from process: Process, out: Pipe) async throws -> Data {
    let child = process
    let pipe = out
    return try await withCheckedThrowingContinuation { continuation in
      Thread.detachNewThread {
        continuation.resume(
          with: Result {
            try child.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            child.waitUntilExit()
            return data
          })
      }
    }
  }
}
