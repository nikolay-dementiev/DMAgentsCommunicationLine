import CommunicationLineWire

/// What the service did when a host command called it, kept as a value so that the command line
/// can end with the status of its class instead of a sentence it would have to parse.
public enum ServiceCause: Equatable, Sendable {
  /// The service answered with a refusal; `code` is its wire code as the service spelled it.
  case refused(code: String, message: String)
  /// Nothing is listening on the socket, or it cannot be reached.
  case unreachable(String)
  /// The service answered with something that is not a response, or one the command cannot use.
  case invalidReply(String)
  /// The socket path does not fit the address structure.
  case pathTooLong(String)

  /// The cause of a failed call to the service: the error that `exchange` threw.
  static func of(connectionError error: any Error) -> ServiceCause {
    switch error {
    case ServiceConnectionError.unreachable(let reason): return .unreachable(reason)
    case ServiceConnectionError.pathTooLong(let path): return .pathTooLong(path)
    default: return .invalidReply("\(error)")
    }
  }
}
