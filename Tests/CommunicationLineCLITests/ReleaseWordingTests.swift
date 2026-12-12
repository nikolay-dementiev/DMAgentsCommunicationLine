import CommunicationLineDomain
import Foundation
import Testing

/// A page may not call a thing open until a release that is already out, or until a release it does
/// not name.
struct ReleaseWordingTests {
  /// The README and every page under `docs`.
  private func pages() throws -> [URL] {
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let docs = try FileManager.default.subpathsOfDirectory(
      atPath: root.appendingPathComponent("docs").path
    ).filter { $0.hasSuffix(".md") }.map { root.appendingPathComponent("docs/" + $0) }
    try #require(!docs.isEmpty, "there are pages under docs")
    return [root.appendingPathComponent("README.md")] + docs
  }

  /// The release numbers (major, minor) that a page names after "open until the", and the unnamed
  /// "first release" or bare "release" wording, which names none.
  private static func openUntil(in text: String) throws -> [(phrase: String, release: [Int]?)] {
    let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    let pattern = try Regex("open until the (?:v?(\\d+)\\.(\\d+)(?:\\.\\d+)? |first )?release")
      .ignoresCase()
    return flat.matches(of: pattern).map { match in
      let phrase = String(flat[match.range])
      let numbers = match.output.dropFirst().compactMap { $0.substring }.compactMap { Int($0) }
      return (phrase, numbers.count == 2 ? numbers : nil)
    }
  }

  /// Wording that is stale when `current` is the version in the programs: an unnamed release, or a
  /// release that is not ahead of `current`.
  static func staleWording(in text: String, current: String) throws -> [String] {
    let have = current.split(separator: ".").prefix(2).compactMap { Int($0) }
    return try openUntil(in: text).filter { found in
      guard let named = found.release else { return true }
      return named.lexicographicallyPrecedes(have) || named == have
    }.map(\.phrase)
  }

  @Test func test_noPage_callsAThingOpenUntilAPastOrUnnamedRelease() throws {
    for page in try pages() {
      let found = try Self.staleWording(
        in: String(contentsOf: page, encoding: .utf8), current: ProductVersion.current)
      #expect(found.isEmpty, "\(page.lastPathComponent) names no release that is ahead: \(found)")
    }
  }

  @Test(arguments: [
    ("open until the v0.1 release", "0.1.0"), ("open until the 0.1.0 release", "0.2.0"),
    ("open until the v0.2 release", "0.2.0"), ("open until the v0.2 release", "0.3.1"),
    ("open until the first release", "0.2.0"), ("it is open until the\nrelease", "1.0.0"),
    ("open until the v0.9 release", "1.0.0"),
  ])
  func test_staleWording_namingAReleaseThatIsOut_isFound(text: String, current: String) throws {
    #expect(
      try Self.staleWording(in: text, current: current).count == 1,
      "\(text.debugDescription) is stale at \(current)")
  }

  @Test(arguments: [
    ("open until the v0.2 release", "0.1.0"), ("open until the 0.3.0 release", "0.2.5"),
    ("open until the v1.0 release", "0.9.0"),
  ])
  func test_staleWording_namingAReleaseAhead_isAccepted(text: String, current: String) throws {
    #expect(
      try Self.staleWording(in: text, current: current).isEmpty,
      "\(text.debugDescription) names a release that is ahead of \(current)")
  }
}
