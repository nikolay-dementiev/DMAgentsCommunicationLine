import Foundation

/// Reads a descriptor to its end, and no more than `limit` bytes.
public enum BoundedInput {
  public struct Fault: Error, CustomStringConvertible {
    public let description: String
  }

  public static func read(_ descriptor: Int32, limit: Int) throws -> Data {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 65_536)
    while true {
      let count = Darwin.read(descriptor, &buffer, buffer.count)
      if count == 0 { return data }
      if count < 0 {
        if errno == EINTR { continue }
        throw Fault(description: "the input cannot be read (errno \(errno))")
      }
      data.append(buffer, count: count)
      guard data.count <= limit else {
        throw Fault(description: "the input is over \(limit) bytes")
      }
    }
  }
}
