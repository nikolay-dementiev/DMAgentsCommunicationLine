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

  public init(sessionID: String, directory: String, stopHookActive: Bool?) {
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
      fields, spec: spec, eventName: spec.stopEvent, active: boolean(fields["stop_hook_active"]))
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
    guard let name = spec.eventNames[event] else {
      throw Fault(description: "this client has no \(event.rawValue) event")
    }
    let read = try read(fields, spec: spec, eventName: name, active: nil)
    guard !read.sessionID.hasPrefix("-") else {
      throw Fault(description: "the input has no usable session_id")
    }
    return read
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
    _ fields: [String: Any], spec: ClientSpec, eventName: String, active: Bool?
  ) throws -> HookInput {
    if spec.sendsEventName, fields["hook_event_name"] as? String != eventName {
      throw Fault(description: "the input is not for the \(eventName) event")
    }
    if !spec.sendsEventName, fields["hook_event_name"] != nil {
      throw Fault(description: "the input is not in the format of this client")
    }
    guard let session = fields[spec.sessionField] as? String, !session.isEmpty,
      session.count <= 200,
      !session.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
    else { throw Fault(description: "the input has no usable session_id") }
    guard let directory = fields["cwd"] as? String, directory.hasPrefix("/") else {
      throw Fault(description: "the input has no absolute cwd")
    }
    return HookInput(sessionID: session, directory: directory, stopHookActive: active)
  }

  private static func boolean(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
      return nil
    }
    return number.boolValue
  }
}
