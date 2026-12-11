import AgentMailTestSupport
import Foundation

struct BinaryMissing: Error, CustomStringConvertible {
  let description: String
}

enum Binaries {
  /// The built executable `name`, found next to the other products of this package.
  static func path(_ name: String, file: String = #filePath) throws -> String {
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
  let errBox = DataBox()
  let reader = Thread {
    errBox.set(err.fileHandleForReading.readDataToEndOfFile())
    errBox.done.signal()
  }
  reader.start()
  let outData = out.fileHandleForReading.readDataToEndOfFile()
  errBox.done.wait()
  process.waitUntilExit()
  return Ran(
    status: process.terminationStatus, stdout: String(decoding: outData, as: UTF8.self),
    stderr: String(decoding: errBox.data, as: UTF8.self))
}

final class DataBox: @unchecked Sendable {
  let done = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var stored = Data()
  func set(_ data: Data) { lock.withLock { stored = data } }
  var data: Data { lock.withLock { stored } }
}

/// Runs a built tool on a real terminal: BSD `script` gives the child a pseudo-terminal as
/// standard input, output and controlling terminal. The tool's own terminal check is unchanged.
final class TerminalRun: @unchecked Sendable {
  private let process = Process()
  private let input = Pipe()
  private let output = Pipe()
  private let lock = NSLock()
  private var collected = ""

  init(_ name: String, _ arguments: [String], environment: [String: String]) throws {
    process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
    process.arguments = ["-q", "/dev/null", try Binaries.path(name)] + arguments
    process.environment = environment
    process.standardInput = input
    process.standardOutput = output
    process.standardError = output
    try process.run()
    output.fileHandleForReading.readabilityHandler = { [weak self] handle in
      let data = handle.availableData
      guard let self, !data.isEmpty else { return }
      self.lock.withLock { self.collected += String(decoding: data, as: UTF8.self) }
    }
  }

  var printed: String { lock.withLock { collected } }

  /// Waits until the terminal shows `text`; `false` when it never does.
  func waitFor(_ text: String, seconds: Double = 15) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      if printed.contains(text) { return true }
      usleep(20_000)
    }
    return false
  }

  func send(_ text: String) {
    input.fileHandleForWriting.write(Data(text.utf8))
  }

  func finish(seconds: Double = 30) -> (status: Int32, printed: String) {
    let deadline = Date().addingTimeInterval(seconds)
    while process.isRunning && Date() < deadline { usleep(20_000) }
    if process.isRunning { process.terminate() }
    process.waitUntilExit()
    output.fileHandleForReading.readabilityHandler = nil
    return (process.terminationStatus, printed)
  }
}
