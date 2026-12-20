import Foundation
import Testing

/// Every relative link of the README and the documents leads to a file and, with a fragment, to a heading.
struct DocLinksTests {
  /// The anchor GitHub gives a heading: lower case, punctuation dropped, spaces turned into hyphens.
  static func anchor(_ heading: String) -> String {
    let kept = heading.lowercased().unicodeScalars.filter {
      CharacterSet.alphanumerics.contains($0) || $0 == " " || $0 == "-" || $0 == "_"
    }
    return String(String.UnicodeScalarView(kept)).replacingOccurrences(of: " ", with: "-")
  }

  static func anchors(of path: String) throws -> Set<String> {
    var inBlock = false
    var found: Set<String> = []
    for line in try Repository.text(path).components(separatedBy: "\n") {
      if line.hasPrefix("```") { inBlock.toggle() }
      guard !inBlock, line.hasPrefix("#") else { continue }
      found.insert(anchor(String(line.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces)))
    }
    return found
  }

  static func links(in path: String) throws -> [String] {
    try links(inText: Repository.text(path))
  }

  static func links(inText text: String) throws -> [String] {
    var inBlock = false
    var found: [String] = []
    for line in text.components(separatedBy: "\n") {
      if line.hasPrefix("```") { inBlock.toggle() }
      guard !inBlock else { continue }
      var rest = Substring(line)
      while let open = rest.range(of: "](") {
        rest = rest[open.upperBound...]
        guard let close = rest.firstIndex(of: ")") else { break }
        found.append(String(rest[..<close]))
        rest = rest[close...]
      }
    }
    return found
  }

  @Test func test_everyRelativeLink_leadsToAFileAndAHeading() throws {
    var broken: [String] = []
    for path in try Repository.documents() {
      let folder = (path as NSString).deletingLastPathComponent
      for link in try Self.links(in: path) where !link.contains("://") && !link.hasPrefix("mailto:")
      {
        let parts = link.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let file = String(parts[0])
        let target =
          file.isEmpty
          ? path : ((folder as NSString).appendingPathComponent(file) as NSString).standardizingPath
        guard
          FileManager.default.fileExists(
            atPath: Repository.root.appendingPathComponent(target).path)
        else {
          broken.append("\(path): \(link) (no such file)")
          continue
        }
        if parts.count == 2, target.hasSuffix(".md"),
          !(try Self.anchors(of: target)).contains(String(parts[1]))
        {
          broken.append("\(path): \(link) (no such heading)")
        }
      }
    }

    #expect(broken == [], "no broken link: \(broken)")
  }

  /// The pages of `docs/`, as the paths the README links.
  @Test func test_theReadmeListsEveryPageOfTheDocsFolder_andOnlyThose() throws {
    let pages = Set(try Repository.documents().filter { $0.hasPrefix("docs/") })
    let section = try #require(
      try Repository.text("README.md").components(separatedBy: "\n## Documentation\n").last?
        .components(separatedBy: "\n## ").first,
      "the README has a Documentation section")
    let listed = Set(try Self.links(inText: section).filter { $0.hasPrefix("docs/") })

    #expect(listed.subtracting(pages) == [], "every listed page exists")
    #expect(pages.subtracting(listed) == [], "every page is listed: \(pages.subtracting(listed))")
  }
}
