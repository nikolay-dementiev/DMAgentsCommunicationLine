import AgentMailShared
import Foundation

/// What `add-agent` and `remove-agent` share: the refusal, the consent and the log line.
struct AgentChange {
  let name: String
  let family: String
  let options: KitArguments
  let dependencies: KitDependencies
  let entry: FlipEntry
  /// The master this change was worked out from.
  let basedOn: Data

  /// The fields of this subcommand that every one of its documents has.
  var blank: [String: Any] = [:]

  var store: MasterStore {
    MasterStore(
      directory: options.settingsDir, writer: dependencies.writer, clock: dependencies.clock)
  }

  var scriptPath: String { "\(options.settingsDir)/agents_settings_\(name).sh" }

  func refuse(_ code: String, _ message: String, more: [String: Any] = [:]) -> KitResult {
    let failure = KitFailure(code: code, message: message)
    // A dry run changes nothing, the log included.
    let missed =
      options.flags.contains("--dry-run")
      ? nil
      : FlipsLog(directory: options.settingsDir, clock: dependencies.clock).tryAppend(
        entry, result: "refused", failure: failure, before: basedOn, after: basedOn)
    if options.json {
      return KitRender.warning(
        document(
          "refused", refusal: ["code": code, "message": message], more: more, status: .refused),
        missed)
    }
    return KitRender.warning(
      KitResult(stdout: "", stderr: "\(code): \(message)\n", status: KitExit.refused.rawValue),
      missed)
  }

  func document(
    _ result: String, refusal: [String: String]? = nil, more: [String: Any] = [:],
    status: KitExit = .done
  ) -> KitResult {
    var fields: [String: Any] = [
      "agent": name, "family": family, "result": result,
      "refusal": refusal.map { $0 as Any } ?? NSNull(),
    ]
    fields.merge(blank) { old, _ in old }
    fields.merge(more) { _, new in new }
    return KitRender.document(fields, status: status)
  }
}
