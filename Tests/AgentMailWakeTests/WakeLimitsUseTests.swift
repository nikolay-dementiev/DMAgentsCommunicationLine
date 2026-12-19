import Foundation
import Testing

struct WakeLimitsUseTests {
  @Test func test_everyLimitOfTheTable_isReadOutsideItsOwnFile() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let sources = root.appendingPathComponent("Sources")
    let home = sources.appendingPathComponent("AgentMailWakeState/WakeLimits.swift")
    let declared = try String(contentsOf: home, encoding: .utf8)
      .split(separator: "\n").compactMap { line -> String? in
        guard let range = line.range(of: "public static let ") else { return nil }
        return line[range.upperBound...].prefix { $0.isLetter || $0.isNumber }.description
      }
    var text = ""
    let walker = try #require(
      FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil), "sources")
    for case let file as URL in walker where file.pathExtension == "swift" && file != home {
      text += try String(contentsOf: file, encoding: .utf8)
    }

    #expect(declared.count > 10, "the constants were found: \(declared.count)")
    for name in declared {
      #expect(text.contains("WakeLimits.\(name)"), "WakeLimits.\(name) is read by nothing")
    }
  }
}
