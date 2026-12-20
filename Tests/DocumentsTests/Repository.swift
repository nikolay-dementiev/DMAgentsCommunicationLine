import Foundation

/// The files of the repository, found from the location of this source file.
enum Repository {
  static let root: URL = {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<3 { url.deleteLastPathComponent() }
    return url
  }()

  static func text(_ path: String) throws -> String {
    try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
  }

  /// Every markdown file of the documents and the README, as a path relative to the root.
  static func documents() throws -> [String] {
    let manager = FileManager.default
    var found = ["README.md"]
    let docs = root.appendingPathComponent("docs")
    for case let name as String in manager.enumerator(atPath: docs.path) ?? NSEnumerator()
    where name.hasSuffix(".md") { found.append("docs/\(name)") }
    return found.sorted()
  }

  /// The text of every fenced block with this language tag in a document.
  static func blocks(_ language: String, in path: String) throws -> [String] {
    let parts = try text(path).components(separatedBy: "```")
    return stride(from: 1, to: parts.count, by: 2).compactMap {
      parts[$0].hasPrefix("\(language)\n") ? String(parts[$0].dropFirst(language.count + 1)) : nil
    }
  }
}

extension Repository {
  /// The status numbers in the first column of the table under a heading of `docs/exit-codes.md`.
  /// Rows of later tables under the same heading are ignored.
  static func statuses(under heading: String, in path: String = "docs/exit-codes.md") throws
    -> [Int32]
  {
    var inSection = false
    var found: [Int32] = []
    var seenTable = false
    for line in try text(path).split(separator: "\n", omittingEmptySubsequences: false) {
      if line.hasPrefix("## ") {
        inSection = line == "## \(heading)"
        seenTable = false
        continue
      }
      guard inSection else { continue }
      if line.hasPrefix("|") {
        seenTable = true
        let cell = line.split(separator: "|", omittingEmptySubsequences: false).dropFirst().first
        if let number = cell.flatMap({ Int32($0.trimmingCharacters(in: .whitespaces)) }) {
          found.append(number)
        }
      } else if seenTable, !line.isEmpty {
        break
      }
    }
    return found
  }
}
