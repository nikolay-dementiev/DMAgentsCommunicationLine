import Foundation

/// `JSONSerialization` keeps one of two equal keys without saying so, which would let a second
/// value replace the one a person read. This finds the first repeated key of a valid document.
enum RepeatedKey {
  static func first(in data: Data) -> String? {
    let bytes = [UInt8](data)
    var objects: [Set<String>?] = []
    var index = 0
    while index < bytes.count {
      switch bytes[index] {
      case UInt8(ascii: "{"): objects.append([])
      case UInt8(ascii: "["): objects.append(nil)
      case UInt8(ascii: "}"), UInt8(ascii: "]"): _ = objects.popLast()
      case UInt8(ascii: "\""):
        let start = index
        index += 1
        while index < bytes.count, bytes[index] != UInt8(ascii: "\"") {
          index += bytes[index] == UInt8(ascii: "\\") ? 2 : 1
        }
        var next = index + 1
        while next < bytes.count, [9, 10, 13, 32].contains(bytes[next]) { next += 1 }
        // A string followed by a colon is a key.
        guard next < bytes.count, bytes[next] == UInt8(ascii: ":"), index < bytes.count,
          let key = text(Data(bytes[start...index]))
        else { break }
        if var keys = objects.last ?? nil {
          if !keys.insert(key).inserted { return key }
          objects[objects.count - 1] = keys
        }
      default: break
      }
      index += 1
    }
    return nil
  }

  private static func text(_ token: Data) -> String? {
    (try? JSONSerialization.jsonObject(with: token, options: .fragmentsAllowed)) as? String
  }
}
