import CommunicationLineWire
import Foundation

/// Turns an answer into the text a person or a script reads.
enum Renderer {
  /// The exact JSON of a result. An encoding failure is thrown, never printed as `null`.
  static func json(_ value: WireValue, encode: (WireValue) throws -> Data) throws -> String {
    String(decoding: try encode(value), as: UTF8.self)
  }

  /// The lines to print for a successful result.
  static func text(_ result: WireValue, as presentation: Presentation) -> [String] {
    let fields: [String: WireValue]
    if case .object(let object) = result { fields = object } else { fields = [:] }
    switch presentation {
    case .acknowledged: return ["ok"]
    case .messageID: return [string(fields["id"])]
    case .token: return [string(fields["token"])]
    case .outcome: return [string(fields["outcome"])]
    case .setting: return [scalar(fields["value"])]
    case .grantID: return [scalar(fields["id"])]
    case .principal:
      return [
        [fields["id"], fields["family"], fields["role"], fields["name"]].map(string).joined(
          separator: "\t")
      ]
    case .principals: return array(fields["principals"]).map(listedPrincipal)
    case .inbox: return inbox(fields)
    case .caller: return caller(fields)
    case .settingList: return settingList(fields)
    case .settingAudit: return settingAudit(fields)
    case .message: return message(fields)
    case .rules:
      return array(fields["rules"]).map {
        [$0["from"], $0["to"]].map(string).joined(separator: "\t")
      }
    case .grants: return array(fields["grants"]).map(grant)
    case .startRules: return array(fields["rules"]).map(startRule)
    case .activity: return activity(fields)
    case .health: return health(fields)
    case .eventStream: return []
    case .cleanup:
      return ["deliveries", "messages", "activity"].map { "\($0): \(scalar(fields[$0]))" }
    }
  }

  /// What `--json` prints for a successful result. The owner listing is an array of objects, so a
  /// script reads it without the wrapper that the wire needs.
  static func jsonBody(_ result: WireValue, as presentation: Presentation) -> WireValue {
    guard presentation == .principals, case .object(let fields) = result,
      let principals = fields["principals"]
    else { return result }
    return principals
  }

  private static func listedPrincipal(_ entry: [String: WireValue]) -> String {
    var listening = "not listening"
    if case .integer(let since)? = entry["listening_since_ms"] {
      listening = "listening since \(since)"
    }
    return [
      string(entry["id"]), string(entry["family"]), string(entry["role"]), string(entry["name"]),
      entry["enabled"] == .bool(true) ? "enabled" : "disabled",
      "pending \(scalar(entry["pending"]))", listening,
    ].joined(separator: "\t")
  }

  /// What is wrong with a `whoami` document, or nil when the text form can show it as it is. The
  /// text form never guesses: a field of the wrong type is a problem, not an empty line.
  static func callerProblem(_ result: WireValue) -> String? {
    guard case .object(let fields) = result else { return "the answer is not an object" }
    guard fields["version"] == .integer(1) else { return "the version is not 1" }
    guard case .string(let kind)? = fields["kind"],
      ["principal", "owner", "observer", "starter"].contains(kind)
    else { return "the kind is missing or unknown" }
    guard case .object(let rights)? = fields["rights"] else { return "there are no rights" }
    guard case .array(let operations)? = rights["operations"], operations.allSatisfy(isString)
    else { return "the operations are not a list of names" }
    guard kind == "principal" else { return nil }
    for key in ["principal_id", "family", "name"] {
      guard case .string? = fields[key] else { return "\(key) is not a string" }
    }
    switch fields["role"] {
    case .string?, .null?: break
    default: return "role is not a string or null"
    }
    guard case .integer? = fields["pending"] else { return "pending is not an integer" }
    switch fields["listening_since_ms"] {
    case .integer?, .null?: break
    default: return "listening_since_ms is not an integer or null"
    }
    guard case .array(let families)? = rights["send_to_families"], families.allSatisfy(isString)
    else { return "send_to_families is not a list of names" }
    guard case .array(let grants)? = rights["read_grants"] else {
      return "read_grants is not a list"
    }
    for grant in grants {
      guard case .object(let entry) = grant, case .string? = entry["target_kind"] else {
        return "a read grant has no target_kind"
      }
      switch entry["expires_at_ms"] {
      case .integer?, .null?: break
      default: return "a read grant has an expiry that is not an integer or null"
      }
    }
    return nil
  }

  /// What is wrong with a `setting list` document, or nil when the text form can show it as it is.
  static func settingListProblem(_ result: WireValue) -> String? {
    guard case .object(let fields) = result else { return "the answer is not an object" }
    guard fields["version"] == .integer(1) else { return "the version is not 1" }
    guard case .array(let entries)? = fields["settings"] else { return "settings is not a list" }
    for item in entries {
      guard case .object(let entry) = item else { return "a setting is not an object" }
      for key in ["key", "type"] {
        guard case .string? = entry[key] else { return "a setting has no \(key)" }
      }
      switch entry["unit"] {
      case .string?, .null?: break
      default: return "a unit is not a string or null"
      }
      guard isScalar(entry["value"]) else { return "a value is not an integer, bool or string" }
      guard case .string(let source)? = entry["source"],
        ["principal", "family", "global", "default"].contains(source)
      else { return "a source is missing or unknown" }
      switch entry["stored"] {
      case .null?: break
      case .array(let rows)?:
        for row in rows {
          guard case .object(let stored) = row, case .string? = stored["scope"] else {
            return "a stored row has no scope"
          }
          switch stored["subject"] {
          case .string?, .null?: break
          default: return "a stored subject is not a string or null"
          }
          guard isScalar(stored["value"]) else { return "a stored value is not a scalar" }
        }
      default: return "stored is not a list or null"
      }
    }
    return nil
  }

  /// What is wrong with a `setting audit` document, or nil when the text form can show it as it is.
  static func settingAuditProblem(_ result: WireValue) -> String? {
    guard case .object(let fields) = result else { return "the answer is not an object" }
    guard fields["version"] == .integer(1) else { return "the version is not 1" }
    guard case .array(let records)? = fields["records"] else { return "records is not a list" }
    for item in records {
      guard case .object(let record) = item else { return "a record is not an object" }
      for key in ["id", "at_ms"] {
        guard case .integer? = record[key] else { return "a record has no integer \(key)" }
      }
      for key in ["actor", "key", "scope"] {
        guard case .string? = record[key] else { return "a record has no \(key)" }
      }
      switch record["subject"] {
      case .string?, .null?: break
      default: return "a subject is not a string or null"
      }
      if case .null? = record["old_value"] {
      } else if !isScalar(record["old_value"]) {
        return "an old value is not a scalar or null"
      }
      guard isScalar(record["new_value"]) else { return "a new value is not a scalar" }
    }
    switch fields["next"] {
    case .integer?, .null?: return nil
    default: return "next is not an integer or null"
    }
  }

  private static func settingAudit(_ fields: [String: WireValue]) -> [String] {
    var lines = array(fields["records"]).map { record in
      [
        record["id"], record["at_ms"], record["actor"], record["key"], record["scope"],
        record["subject"], record["old_value"], record["new_value"],
      ].map(scalarOrEmpty).joined(separator: "\t")
    }
    if case .integer(let next)? = fields["next"] { lines.append("next: \(next)") }
    return lines
  }

  private static func isScalar(_ value: WireValue?) -> Bool {
    switch value {
    case .integer?, .bool?, .string?: return true
    default: return false
    }
  }

  private static func settingList(_ fields: [String: WireValue]) -> [String] {
    let entries = array(fields["settings"])
    var lines = entries.map {
      [$0["key"], $0["value"], $0["source"], $0["type"], $0["unit"]].map(scalarOrEmpty)
        .joined(separator: "\t")
    }
    for entry in entries {
      guard case .array(let rows)? = entry["stored"] else { continue }
      for case .object(let row) in rows {
        lines.append(
          [
            "stored", string(entry["key"]), string(row["scope"]), scalarOrEmpty(row["subject"]),
            scalarOrEmpty(row["value"]),
          ].joined(separator: "\t"))
      }
    }
    return lines
  }

  private static func isString(_ value: WireValue) -> Bool {
    if case .string = value { return true }
    return false
  }

  private static func caller(_ fields: [String: WireValue]) -> [String] {
    var lines = ["kind: \(string(fields["kind"]))"]
    if case .string = fields["principal_id"] {
      lines.append("id: \(string(fields["principal_id"]))")
      lines.append("family: \(string(fields["family"]))")
      if case .string = fields["role"] { lines.append("role: \(string(fields["role"]))") }
      lines.append("name: \(string(fields["name"]))")
      if case .integer(let since)? = fields["listening_since_ms"] {
        lines.append("listening: since \(since)")
      } else {
        lines.append("listening: no")
      }
      lines.append("pending: \(scalar(fields["pending"]))")
    }
    guard case .object(let rights)? = fields["rights"] else { return lines }
    if case .array(let names)? = rights["operations"] {
      lines.append("operations: " + names.map(string).joined(separator: ", "))
    }
    if case .array(let families)? = rights["send_to_families"] {
      lines.append("send to: " + families.map(string).joined(separator: ", "))
    }
    for grant in array(rights["read_grants"]) {
      let target =
        string(grant["target_kind"]) == "global"
        ? "global" : "\(string(grant["target_kind"])) \(string(grant["target"]))"
      var until = "never"
      if case .integer(let at)? = grant["expires_at_ms"] { until = String(at) }
      lines.append("read grant: \(target) until \(until)")
    }
    return lines
  }

  private static func inbox(_ fields: [String: WireValue]) -> [String] {
    var lines = array(fields["entries"]).map {
      [$0["id"], $0["sender"], $0["created_at_ms"], $0["subject"], $0["mail_id"]].map(
        scalarOrEmpty
      ).joined(
        separator: "\t")
    }
    if case .integer(let next)? = fields["next"] { lines.append("next: \(next)") }
    return lines
  }

  private static func activity(_ fields: [String: WireValue]) -> [String] {
    var lines = array(fields["records"]).map { record -> String in
      var targets: [String] = []
      if case .array(let items)? = record["targets"] { targets = items.map { string($0) } }
      return [
        scalar(record["id"]), scalar(record["at_ms"]), string(record["actor"]),
        string(record["operation"]), string(record["outcome"]), targets.joined(separator: ","),
      ].joined(separator: "\t")
    }
    if case .integer(let next)? = fields["next"] { lines.append("next: \(next)") }
    return lines
  }

  private static func health(_ fields: [String: WireValue]) -> [String] {
    var lines = ["started: \(scalar(fields["started_at_ms"]))"]
    if case .object(let storage)? = fields["storage"] {
      lines.append(
        "storage: \(scalar(storage["used_bytes"])) of \(scalar(storage["budget_bytes"])) bytes, "
          + "warning at \(scalar(storage["warning_percent"]))%, "
          + "refusing sends at \(scalar(storage["refusal_percent"]))%")
    }
    if case .array(let warnings)? = fields["warnings"] {
      lines += warnings.map { "warning: \(string($0))" }
    }
    lines += array(fields["pending"]).map {
      "pending: \(string($0["principal"]))\t\(scalar($0["count"]))"
    }
    lines.append("not listening with pending: \(scalar(fields["not_listening_with_pending"]))")
    lines.append("overdue: \(scalar(fields["overdue_count"]))")
    lines += array(fields["overdue"]).map {
      "\(string($0["message"]))\t\(string($0["recipient"]))\t\(scalar($0["age_seconds"]))s"
    }
    lines.append(lastCleanup(fields["last_cleanup"]))
    return lines
  }

  private static func lastCleanup(_ value: WireValue?) -> String {
    guard case .object(let fields)? = value else { return "last cleanup: none" }
    guard case .bool(true)? = fields["ok"] else {
      return "last cleanup: \(scalar(fields["at_ms"])) failed"
    }
    return "last cleanup: \(scalar(fields["at_ms"])) deliveries=\(scalar(fields["deliveries"])) "
      + "messages=\(scalar(fields["messages"])) activity=\(scalar(fields["activity"]))"
  }

  private static func message(_ fields: [String: WireValue]) -> [String] {
    var recipients: [String] = []
    if case .array(let items)? = fields["recipients"] { recipients = items.map { string($0) } }
    return [
      "From: \(string(fields["sender"]))", "To: \(recipients.joined(separator: ", "))",
      "Subject: \(string(fields["subject"]))", "Mail-Id: \(string(fields["mail_id"]))", "",
      body(fields["body"]),
    ]
  }

  private static func startRule(_ entry: [String: WireValue]) -> String {
    [
      scalar(entry["id"]), string(entry["agent"]),
      "\(string(entry["source_kind"])):\(string(entry["source"]))", string(entry["kind"]),
      entry["revoked_at_ms"].map(scalarOrEmpty) ?? "",
    ].joined(separator: "\t")
  }

  private static func grant(_ entry: [String: WireValue]) -> String {
    let target = entry["target"].map(scalar).flatMap { $0.isEmpty ? nil : $0 }
    return [
      scalar(entry["id"]), "\(string(entry["reader_kind"])):\(string(entry["reader"]))",
      string(entry["target_kind"]) + (target.map { ":\($0)" } ?? ""),
      entry["expires_at_ms"].map(scalarOrEmpty) ?? "", scalar(entry["revoked"]),
    ].joined(separator: "\t")
  }

  // MARK: - Value helpers

  private static func array(_ value: WireValue?) -> [[String: WireValue]] {
    guard case .array(let items)? = value else { return [] }
    return items.compactMap { item in
      if case .object(let fields) = item { return fields }
      return nil
    }
  }

  private static func string(_ value: WireValue?) -> String {
    scalar(value)
  }

  /// A message body keeps its line breaks and tabs so that it stays readable; every other control
  /// character is escaped like in any other field.
  private static func body(_ value: WireValue?) -> String {
    guard case .string(let text)? = value else { return "" }
    return escaped(text, keepingLayout: true)
  }

  /// Text chosen by an agent can carry terminal control sequences. Printing it raw would let one
  /// agent drive the terminal of the person reading it, so control characters are written as
  /// `\u{1b}`. Bidirectional controls and the Unicode line and paragraph separators are escaped
  /// too: they can reorder or hide text on screen. `--json` is not affected: it prints the text
  /// exactly.
  static func escaped(_ text: String, keepingLayout: Bool = false) -> String {
    var result = ""
    for scalar in text.unicodeScalars {
      let value = scalar.value
      let isControl =
        value < 0x20 || value == 0x7F || (0x80...0x9F).contains(value)
        || (0x202A...0x202E).contains(value) || (0x2066...0x2069).contains(value)
        || value == 0x2028 || value == 0x2029
        // Zero width and direction marks: they make one path look like another.
        || (0x200B...0x200F).contains(value) || [0x061C, 0x180E, 0x2060, 0xFEFF].contains(value)
      let isLayout = keepingLayout && (value == 0x0A || value == 0x09)
      if isControl && !isLayout {
        result += "\\u{" + String(value, radix: 16) + "}"
      } else {
        result.unicodeScalars.append(scalar)
      }
    }
    return result
  }

  private static func scalarOrEmpty(_ value: WireValue?) -> String { scalar(value) }

  private static func scalar(_ value: WireValue?) -> String {
    switch value {
    case .string(let text)?: return escaped(text)
    case .integer(let number)?: return String(number)
    case .bool(let flag)?: return flag ? "true" : "false"
    default: return ""
    }
  }
}
