import AgentMailTestSupport
import Foundation
import Testing

struct BinaryMissing: Error, CustomStringConvertible {
  let description: String
}

enum Binaries {
  /// The built executable `name`, found next to the other products of this package.
  static func path(_ name: String, file: String = #filePath) throws -> String {
    if let built = BuiltProducts.program(name) { return built }
    var url = URL(fileURLWithPath: file)
    for _ in 0..<3 { url.deleteLastPathComponent() }
    for relative in [".build/out/Products/Debug/\(name)", ".build/debug/\(name)"] {
      let candidate = url.appendingPathComponent(relative).path
      if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
    }
    throw BinaryMissing(description: "\(name) is not built; run `swift build` first")
  }
}

struct Ran {
  let status: Int32
  let stdout: String
  let stderr: String
}

/// Runs a built tool with pipes (no terminal), as a script would. The wait for the child runs off
/// the concurrency pool so that it cannot hold up the timers of other tests.
func runPlain(_ name: String, _ arguments: [String], environment: [String: String]) async throws
  -> Ran
{
  try await OffPool.run { try runPlainBlocking(name, arguments, environment: environment) }
}

private func runPlainBlocking(
  _ name: String, _ arguments: [String], environment: [String: String]
) throws -> Ran {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: try Binaries.path(name))
  process.arguments = arguments
  process.environment = environment
  let out = Pipe()
  let err = Pipe()
  process.standardOutput = out
  process.standardError = err
  process.standardInput = FileHandle.nullDevice
  try process.run()
  let (outData, errData) = Blocking.collect(process, out: out, err: err)
  return Ran(
    status: process.terminationStatus, stdout: String(decoding: outData, as: UTF8.self),
    stderr: String(decoding: errData, as: UTF8.self))
}

/// Runs a built tool on a real terminal: BSD `script` gives the child a pseudo-terminal as
/// standard input, output and controlling terminal. The tool's own terminal check is unchanged.
final class TerminalRun: @unchecked Sendable {
  /// `script` can drop what a child printed just before it ended. The shell below stays on the
  /// terminal after the tool: it prints this line, so every byte of the tool is already through
  /// when the harness sees it, and then waits for the harness to let it go with the tool's status.
  private static let endOfTool = "__tool_ended__"
  private static let holdOpen =
    "\"$@\"; status=$?; echo \(endOfTool); read -r _; exit $status"

  private let process = Process()
  private let input = Pipe()
  private let output = Pipe()
  private let lock = NSLock()
  private var collected = ""
  private let reading = DispatchGroup()

  convenience init(_ name: String, _ arguments: [String], environment: [String: String]) throws {
    try self.init(
      executable: try Binaries.path(name), arguments: arguments, environment: environment)
  }

  /// `readDelay` holds back each read of the terminal, so a test can make the reader slower than
  /// the exit of the child.
  init(
    executable: String, arguments: [String], environment: [String: String],
    readDelay: Duration = .zero
  ) throws {
    let delayMilliseconds = Int(readDelay / .milliseconds(1))
    process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
    process.arguments =
      ["-q", "/dev/null", "/bin/sh", "-c", Self.holdOpen, "sh", executable] + arguments
    process.environment = environment
    process.standardInput = input
    process.standardOutput = output
    process.standardError = output
    try process.run()
    // A thread of its own reads to the end of file, so nothing the child wrote can be left in the
    // pipe when `finish` returns.
    reading.enter()
    let handle = output.fileHandleForReading
    Thread.detachNewThread { [weak self, reading] in
      while true {
        if delayMilliseconds > 0 { Blocking.pause(milliseconds: delayMilliseconds) }
        let data = Blocking.available(handle)
        if data.isEmpty { break }
        self?.lock.withLock { self?.collected += String(decoding: data, as: UTF8.self) }
      }
      reading.leave()
    }
  }

  var isRunning: Bool { process.isRunning }

  /// What the tool printed, without the lines of the shell that holds the terminal open.
  var printed: String {
    let text = lock.withLock { collected }
    return text.range(of: Self.endOfTool).map { String(text[..<$0.lowerBound]) } ?? text
  }

  private var toolHasEnded: Bool {
    lock.withLock { collected.contains(Self.endOfTool) }
  }

  /// Waits until the terminal shows `text`; `false` when it never does.
  func waitFor(_ text: String, seconds: Double = hangGuard) async -> Bool {
    await eventually(within: .seconds(seconds)) { printed.contains(text) }
  }

  func send(_ text: String) {
    input.fileHandleForWriting.write(Data(text.utf8))
  }

  func finish(seconds: Double = hangGuard) async -> (status: Int32, printed: String) {
    let process = process
    _ = await eventually(within: .seconds(seconds)) { toolHasEnded || !process.isRunning }
    let released = toolHasEnded
    if released && process.isRunning { send("\n") }
    let reading = reading
    let complete = await OffPool.blocking {
      if !Blocking.waitForExit(process, seconds: released ? seconds : 0) { process.terminate() }
      _ = Blocking.waitForExit(process, seconds: hangGuard)
      return Blocking.join(reading, seconds: hangGuard)
    }
    if !complete { Issue.record("the terminal output of \(process.arguments ?? []) did not end") }
    return (process.terminationStatus, printed)
  }
}
