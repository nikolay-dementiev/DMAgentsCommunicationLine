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
    guard let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw Fault(description: "the input is not a JSON object")
    }
    // Some clients run the hooks of another one; their input must not pass for it.
    for foreign in ["cursor_version", "conversation_id", "workspace_roots"]
    where fields[foreign] != nil {
      throw Fault(description: "the input of another client: it has \(foreign)")
    }
    let spec = ClientSpec.of(client)
    for required in spec.requiredFields where fields[required] == nil {
      throw Fault(description: "the input has no \(required)")
    }
    guard fields["hook_event_name"] as? String == spec.stopEvent else {
      throw Fault(description: "the input is not for the \(spec.stopEvent) event")
    }
    guard let session = fields["session_id"] as? String, !session.isEmpty, session.count <= 200,
      !session.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
    else { throw Fault(description: "the input has no usable session_id") }
    guard let directory = fields["cwd"] as? String, directory.hasPrefix("/") else {
      throw Fault(description: "the input has no absolute cwd")
    }
    return HookInput(
      sessionID: session, directory: directory,
      stopHookActive: boolean(fields["stop_hook_active"]))
  }

  private static func boolean(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
      return nil
    }
    return number.boolValue
  }
}
