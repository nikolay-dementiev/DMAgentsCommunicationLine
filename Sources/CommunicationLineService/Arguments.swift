import CommunicationLineWire

/// Typed access to the arguments of one request. A missing or mistyped argument is a bad request.
struct Arguments {
  let values: [String: WireValue]

  func string(_ key: String) throws -> String {
    guard let value = try optionalString(key) else {
      throw RequestError.badRequest("argument \(key) is required")
    }
    return value
  }

  func optionalString(_ key: String) throws -> String? {
    switch values[key] {
    case nil, .null?: return nil
    case .string(let value)?: return value
    default: throw RequestError.badRequest("argument \(key) must be a string")
    }
  }

  func integer(_ key: String) throws -> Int64 {
    guard let value = try optionalInteger(key) else {
      throw RequestError.badRequest("argument \(key) is required")
    }
    return value
  }

  func optionalInteger(_ key: String) throws -> Int64? {
    switch values[key] {
    case nil, .null?: return nil
    case .integer(let value)?: return value
    default: throw RequestError.badRequest("argument \(key) must be an integer")
    }
  }

  func strings(_ key: String) throws -> [String] {
    guard case .array(let items)? = values[key] else {
      throw RequestError.badRequest("argument \(key) must be a list of strings")
    }
    return try items.map { item in
      guard case .string(let text) = item else {
        throw RequestError.badRequest("argument \(key) must be a list of strings")
      }
      return text
    }
  }

  func optionalBool(_ key: String) throws -> Bool? {
    switch values[key] {
    case nil, .null?: return nil
    case .bool(let value)?: return value
    default: throw RequestError.badRequest("argument \(key) must be true or false")
    }
  }

  /// A required string that names one value of a closed set.
  func oneOf<Value: RawRepresentable & CaseIterable>(_ key: String) throws -> Value
  where Value.RawValue == String {
    guard let value = Value(rawValue: try string(key)) else {
      let names = Value.allCases.map(\.rawValue).joined(separator: ", ")
      throw RequestError.badRequest("argument \(key) must be one of \(names)")
    }
    return value
  }
}
