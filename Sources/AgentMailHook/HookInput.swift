import Foundation

/// What a client says on stdin when a turn ends, reduced to what the hook uses. Nothing else of
/// the input is decoded.
public struct HookInput: Sendable, Equatable {
  /// A refusal names the field, never its value.
  public struct Fault: Error, CustomStringConvertible {
    public let description: String
  }

  public let sessionID: String
  public let directory: String
  /// Nil when the client does not say it as a boolean: a turn is forced only on a clear `false`.
  public let stopHookActive: Bool?

  /// A session start that only follows a compaction of the context: the session was running.
  public let compaction: Bool

  /// Nil for a client that cannot be woken.
  public let facts: SessionFacts?

  public init(
    sessionID: String, directory: String, stopHookActive: Bool?, compaction: Bool = false,
    facts: SessionFacts? = nil
  ) {
    self.facts = facts
    self.compaction = compaction
    self.sessionID = sessionID
    self.directory = directory
    self.stopHookActive = stopHookActive
  }

  public static func stop(_ data: Data, client: ClientKind) throws -> HookInput {
    let spec = ClientSpec.of(client)
    let fields = try object(data)
    for required in spec.requiredFields where fields[required] == nil {
      throw Fault(description: "the input has no \(required)")
    }
    return try read(
      fields, spec: spec, eventNames: [spec.stopEvent], active: boolean(fields["stop_hook_active"]))
  }

  /// The other events carry the person's prompt or the reason a session ended; only the session and
  /// the folder are read, and a session id the service would refuse is refused here.
  public static func event(_ data: Data, event: HookEvent, client: ClientKind) throws -> HookInput {
    let fields = try object(data)
    let spec = ClientSpec.of(client)
    let needed = (spec.sendsEventName ? ["hook_event_name"] : []) + [spec.sessionField, "cwd"]
    for required in needed where fields[required] == nil {
      throw Fault(description: "the input has no \(required)")
    }
    guard let names = spec.eventNames[event] else {
      throw Fault(description: "this client has no \(event.rawValue) event")
    }
    let read = try read(fields, spec: spec, eventNames: names, active: nil)
    // The only place that looks at `source`, and the value is not kept.
    guard event == .sessionStart, fields["source"] as? String == "compact" else { return read }
    return HookInput(
      sessionID: read.sessionID, directory: read.directory, stopHookActive: nil, compaction: true,
      facts: read.facts)
  }

  private static func object(_ data: Data) throws -> [String: Any] {
    guard let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw Fault(description: "the input is not a JSON object")
    }
    // Some clients run the hooks of another one; their input must not pass for it.
    for foreign in ["cursor_version", "conversation_id", "workspace_roots"]
    where fields[foreign] != nil {
      throw Fault(description: "the input of another client: it has \(foreign)")
    }
    return fields
  }

  private static func read(
    _ fields: [String: Any], spec: ClientSpec, eventNames: [String], active: Bool?
  ) throws -> HookInput {
    if spec.sendsEventName,
      !eventNames.contains(where: { fields["hook_event_name"] as? String == $0 })
    {
      throw Fault(
        description: "the input is not for the \(eventNames.joined(separator: " or ")) event")
    }
    if !spec.sendsEventName, fields["hook_event_name"] != nil {
      throw Fault(description: "the input is not in the format of this client")
    }
    guard let session = fields[spec.sessionField] as? String, !session.isEmpty,
      session.utf8.count <= 200, !session.hasPrefix("-"),
      !session.unicodeScalars.contains(where: {
        [.control, .format, .lineSeparator, .paragraphSeparator].contains(
          $0.properties.generalCategory)
      })
    else { throw Fault(description: "the input has no usable \(spec.sessionField)") }
    guard let directory = fields["cwd"] as? String, directory.hasPrefix("/") else {
      throw Fault(description: "the input has no absolute cwd")
    }
    return HookInput(
      sessionID: session, directory: directory, stopHookActive: active,
      facts: spec.kind == .claudeCode ? facts(fields, stopEvent: spec.stopEvent) : nil)
  }

  private static func facts(_ fields: [String: Any], stopEvent: String) -> SessionFacts {
    let end: String? =
      switch fields["hook_event_name"] as? String {
      case stopEvent: "finished"
      case "Interrupt": "interrupted"
      case "StopFailure": "failed"
      default: nil
      }
    // Only the count is taken: what runs there is not for this program to read.
    let background = (fields["background_tasks"] as? [Any]).map { $0.isEmpty ? "none" : "some" }
    // `plan` skips the checks in some sessions and not in others, so it is not known.
    let permissions =
      switch fields["permission_mode"] as? String {
      case "default", "acceptEdits", "auto", "dontAsk": "asked"
      case "bypassPermissions": "skipped"
      default: "unknown"
      }
    return SessionFacts(end: end, background: background ?? "unknown", permissions: permissions)
  }

  private static func boolean(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
      return nil
    }
    return number.boolValue
  }
}
