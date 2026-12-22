import Foundation
import Testing

/// A store folder under /tmp stays there unless the test that made it removes it.
struct ShortFolderGuardTests {
  @Test func test_everyShortStoreFolder_isNamedAndRemovedByItsTest() throws {
    let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let own = URL(fileURLWithPath: #filePath).lastPathComponent
    let named = /let (\w+) = shortFolder\(\)/
    var left: [String] = []
    for name in try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    where name.hasSuffix(".swift") && name != own {
      let lines = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
        .split(separator: "\n", omittingEmptySubsequences: false)
      for (index, line) in lines.enumerated()
      where line.contains("shortFolder()") && !line.contains("func shortFolder()") {
        let next = index + 1 < lines.count ? lines[index + 1] : ""
        guard let found = line.firstMatch(of: named),
          next.contains("removeItem(at: \(found.1))")
        else {
          left.append("\(name):\(index + 1)")
          continue
        }
      }
    }
    #expect(left.isEmpty, "name the folder and remove it on the next line: \(left)")
  }
}
