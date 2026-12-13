import CommunicationLineWire
import Foundation

/// One failed command line: the code of its error document, its message, what text mode prints and
/// the exit status. Every failure ends in exactly one of these, and the report writes it once.
struct CommandFailure: Error {
  enum Code {
    case cli(CLIErrorCode)
    case wire(WireErrorCode)
  }

  let code: Code
  /// The sentence of text mode without `commline: ` and without the help pointer.
  let message: String
  /// The lines text mode prints.
  let text: [String]
  /// More fields of the error object, beside `code` and `message`.
  var fields: [String: WireValue] = [:]

  init(_ code: CLIErrorCode, _ message: String, text: [String]? = nil) {
    self.code = .cli(code)
    self.message = message
    self.text = text ?? ["commline: \(message)"]
  }

  /// A failure with the wire code of what the service did, and a sentence of the command's own.
  init(wire code: WireErrorCode, _ message: String) {
    self.code = .wire(code)
    self.message = message
    text = ["commline: \(message)"]
  }

  /// A refusal by the service: its wire code and its message.
  init(_ failure: WireFailure) {
    code = .wire(failure.code)
    message = failure.message
    text = ["commline: \(failure.code.rawValue): \(failure.message)"]
  }

  var name: String {
    switch code {
    case .cli(let code): return code.rawValue
    case .wire(let code): return code.rawValue
    }
  }

  var status: CommandExitStatus {
    switch code {
    case .cli(let code): return code.exitStatus
    case .wire(let code): return CommandExitStatus(failureClass: code.errorClass)
    }
  }
}

/// The one way a failure leaves the command line: its text lines, or under `--json` one error
/// document. Nothing else writes a failure to standard error.
struct FailureReport {
  let asJSON: Bool
  let write: (String) -> Void
  let encode: (WireValue) throws -> Data

  func report(_ failure: CommandFailure) -> Int32 {
    if asJSON {
      write(document(of: failure))
    } else {
      failure.text.forEach(write)
    }
    return failure.status.rawValue
  }

  /// A line about something the command goes on after. A caller that asked for JSON gets one
  /// document per run, so for it there is none.
  func notice(_ line: String) {
    if !asJSON { write(line) }
  }

  /// When even the document cannot be encoded, a fixed one with the same code is printed: the code
  /// is a name from a fixed list, so it needs no encoding.
  private func document(of failure: CommandFailure) -> String {
    var error = failure.fields
    error["code"] = .string(failure.name)
    error["message"] = .string(failure.message)
    let body = WireValue.object(["error": .object(error)])
    do {
      return try Renderer.json(body, encode: encode)
    } catch {
      return "{\"error\":{\"code\":\"\(failure.name)\","
        + "\"message\":\"cannot encode the message of this error\"}}"
    }
  }
}
