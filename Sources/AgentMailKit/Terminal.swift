import Foundation

/// A person at a keyboard. The tools that change what mail does refuse to run without one: an
/// agent that runs a tool from a script has none.
public protocol Terminal: Sendable {
  /// `true` only when input, output and the controlling terminal are all a real terminal.
  var isInteractive: Bool { get }
  /// Shows `question` and returns the line typed, or `nil` at the end of input.
  func ask(_ question: String) -> String?
}

public struct PosixTerminal: Terminal {
  private let input: Int32
  private let output: Int32
  private let controllingTerminal: String
  private let errorOutput: Int32

  public init(
    input: Int32 = STDIN_FILENO, output: Int32 = STDOUT_FILENO,
    controllingTerminal: String = "/dev/tty", errorOutput: Int32 = STDERR_FILENO
  ) {
    self.input = input
    self.output = output
    self.controllingTerminal = controllingTerminal
    self.errorOutput = errorOutput
  }

  public var isInteractive: Bool {
    guard isatty(input) == 1, isatty(output) == 1 else { return false }
    let descriptor = open(controllingTerminal, O_RDWR | O_NOCTTY)
    guard descriptor >= 0 else { return false }
    close(descriptor)
    return true
  }

  public func ask(_ question: String) -> String? {
    let bytes = Array(question.utf8)
    let written = bytes.withUnsafeBufferPointer { write(output, $0.baseAddress, $0.count) }
    guard written == bytes.count else {
      let cause = written < 0 ? String(cString: strerror(errno)) : "short write"
      let notice = Array("the question could not be shown (\(cause)); it counts as declined\n".utf8)
      _ = notice.withUnsafeBufferPointer { write(errorOutput, $0.baseAddress, $0.count) }
      return nil
    }
    var line: [UInt8] = []
    var byte: UInt8 = 0
    while line.count < 512 {
      let count = read(input, &byte, 1)
      if count <= 0 { return line.isEmpty ? nil : String(decoding: line, as: UTF8.self) }
      if byte == UInt8(ascii: "\n") { break }
      line.append(byte)
    }
    return String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
