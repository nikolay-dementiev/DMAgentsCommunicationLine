import Foundation

/// Reads a list the service answers page by page, and hands it on as one answer.
public struct WholeListConnection: ServiceConnection {
  /// The lists that keep revoked rows for ever, and so can outgrow one frame.
  private static let rows = ["grant.list": "grants", "start_rule.list": "rules"]

  private let connection: any ServiceConnection

  public init(_ connection: any ServiceConnection) { self.connection = connection }

  public func exchange(_ request: WireRequest) throws -> WireResponse {
    try whole(request) { try connection.exchange($0) }
  }

  public func exchange(_ request: WireRequest, deadline: Date) throws -> WireResponse {
    try whole(request) { try connection.exchange($0, deadline: deadline) }
  }

  private func whole(
    _ request: WireRequest, _ send: (WireRequest) throws -> WireResponse
  ) throws -> WireResponse {
    guard let key = Self.rows[request.operation] else { return try send(request) }
    var all: [WireValue] = []
    var after: Int64 = 0
    while true {
      var arguments = request.arguments
      arguments["after"] = .integer(after)
      let response = try send(
        WireRequest(token: request.token, operation: request.operation, arguments: arguments))
      // A failure, or an answer that is no such list, is for the caller to read as it is.
      guard case .object(var fields)? = response.result, case .array(let page)? = fields[key]
      else { return response }
      all += page
      guard case .integer(let next)? = fields["next"] else {
        fields[key] = .array(all)
        fields["next"] = nil
        return .success(.object(fields))
      }
      // A cursor that does not move on would ask for ever.
      guard next > after else { throw ServiceConnectionError.invalidResponse }
      after = next
    }
  }
}
