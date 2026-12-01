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

  @Test func test_noPage_callsAThingOpenUntilAPastOrUnnamedRelease() throws {
    let stale = try Regex("open until the (v?0\\.1(\\.0)? |first )?release").ignoresCase()

    for page in try pages() {
      // A sentence may break across lines.
      let text = try String(contentsOf: page, encoding: .utf8)
        .split(whereSeparator: \.isWhitespace).joined(separator: " ")
      let found = text.matches(of: stale).map { String(text[$0.range]) }
      #expect(found.isEmpty, "\(page.lastPathComponent) names no release that is ahead: \(found)")
    }
  }
}
