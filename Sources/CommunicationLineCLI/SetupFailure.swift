import CommunicationLineSetup
import CommunicationLineWire

/// How `setup plan` ends when it makes no plan: the refusal of the answers, or the list of the
/// checks that failed. The paths and names in them come from files, so text mode escapes them.
enum SetupFailure {
  static func answers(_ refusal: AnswersRefusal, file: String) -> CommandFailure {
    let message = "\(file): \(refusal)"
    var failure = CommandFailure(
      .answersRefused, message,
      text: ["commline: setup plan: \(refusal.code.rawValue): \(Renderer.escaped(message))"])
    failure.fields = [
      "reason": .string(refusal.code.rawValue), "file": .string(file),
      "field": .string(refusal.field),
    ]
    return failure
  }

  /// `command` is the words of the command that failed: `setup apply` or `setup link`.
  static func plan(_ invalid: PlanInvalid, file: String, command: [String]) -> CommandFailure {
    applyFailure(.answersRefused, "plan_invalid", invalid.reason, file, command)
  }

  static func refused(_ refusal: ApplyRefused, file: String, command: [String]) -> CommandFailure {
    applyFailure(
      command == ["setup", "undo"] ? .undoRefused : .applyRefused, refusal.code,
      refusal.reason + "; nothing was changed", file, command)
  }

  static func incomplete(_ failure: ApplyIncomplete, file: String, command: [String])
    -> CommandFailure
  {
    applyFailure(
      command == ["setup", "undo"] ? .undoIncomplete : .applyIncomplete, "step_failed",
      failure.reason, file, command)
  }

  private static func applyFailure(
    _ code: CLIErrorCode, _ reason: String, _ detail: String, _ file: String, _ command: [String]
  ) -> CommandFailure {
    let message = "\(file): \(detail)"
    var failure = CommandFailure(
      code, message,
      text: ["commline: \(command.joined(separator: " ")): \(reason): \(Renderer.escaped(message))"]
    )
    failure.fields = ["reason": .string(reason), "file": .string(file)]
    return failure
  }

  static func checks(_ refused: PlanRefused) -> CommandFailure {
    var failure = CommandFailure(
      .planChecksFailed, "\(refused.failures.count) check(s) failed",
      text: refused.failures.map {
        "commline: setup plan: \($0.code.rawValue): "
          + Renderer.escaped("\($0.field): \($0.reason)")
      })
    failure.fields["failures"] = .array(
      refused.failures.map {
        .object([
          "code": .string($0.code.rawValue), "field": .string($0.field),
          "reason": .string($0.reason),
        ])
      })
    return failure
  }
}
