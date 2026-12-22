import CommunicationLineSetup
import Foundation
import Testing

private let entry = #"{"hooks":[{"type":"command","command":"/p/mail-hook"}]}"#

private func add(_ text: String, event: String = "Stop") throws -> HookFile.Change {
  try HookFile.adding(Data(entry.utf8), to: Data(text.utf8), event: event)
}

private func string(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

private func parsed(_ data: Data) throws -> NSObject {
  try #require(try JSONSerialization.jsonObject(with: data) as? NSObject, "a document")
}

struct HookFileTests {
  @Test(arguments: [
    "{}", "{ }\n", #"{"model":"x"}"#, "{\n  \"model\": \"x\"\n}\n",
    "{\r\n\t\"hooks\": {}\r\n}\r\n", #"{"hooks":{"Stop":[]}}"#,
    #"{"hooks":{"Stop":[{"hooks":[]}]},"note":"hooks"}"#, #"{"a":{"hooks":1},"b":"\"hooks\""}"#,
  ])
  func test_adding_putsOneEntryLast_andChangesNothingElse(before: String) throws {
    let change = try add(before)

    var expected = try #require(
      try JSONSerialization.jsonObject(with: Data(before.utf8)) as? [String: Any], "object")
    var hooks = expected["hooks"] as? [String: Any] ?? [:]
    var list = hooks["Stop"] as? [Any] ?? []
    list.append(try JSONSerialization.jsonObject(with: Data(entry.utf8)))
    hooks["Stop"] = list
    expected["hooks"] = hooks
    #expect(try parsed(change.data) == expected as NSDictionary, "\(string(change.data))")
    #expect(
      try HookFile.removing(Data(entry.utf8), from: change, event: "Stop") == Data(before.utf8))
  }

  @Test(arguments: [
    "", "[]", "\u{FEFF}{}", "{\"a\":1,\"a\":2}", #"{"a":1,"\u0061":2}"#, #"{"hooks":null}"#,
    #"{"hooks":[]}"#, #"{"hooks":{"Stop":{}}}"#, #"{"hooks":{"Stop":null}}"#, "{} x",
    "{\"a\":1,}", "// c\n{}", "{\"a\":\"\u{0}\"}",
    String(repeating: "{\"a\":", count: 80) + "1" + String(repeating: "}", count: 80),
  ])
  func test_aFileThatCannotBeSplicedSafely_isRefused(text: String) {
    #expect(throws: HookFile.Refusal.self, "\(text.prefix(40))") { try add(text) }
  }

  @Test func test_removing_afterAnEdit_takesOnlyTheOneEqualEntry() throws {
    let change = try add("{\n  \"model\": \"x\"\n}\n")
    let edited = string(change.data).replacingOccurrences(of: "\"x\"", with: "\"y\"")

    let left = try HookFile.removing(
      Data(entry.utf8), from: .init(data: Data(edited.utf8), made: change.made), event: "Stop")

    #expect(try parsed(left) == ["model": "y"] as NSDictionary, "\(string(left))")
  }

  @Test func test_removing_whenTheEntryIsThereTwice_isRefused() throws {
    let twice = #"{"hooks":{"Stop":["# + entry + "," + entry + "]}}"

    #expect(throws: HookFile.Refusal.self, "which one is ours cannot be told") {
      try HookFile.removing(
        Data(entry.utf8), from: .init(data: Data(twice.utf8), made: []), event: "Stop")
    }
  }

  @Test func test_removing_keepsAContainerThatWasThereBefore() throws {
    let change = try add(#"{"hooks":{"Stop":[]}}"#)

    let left = try HookFile.removing(Data(entry.utf8), from: change, event: "Stop")

    #expect(string(left) == #"{"hooks":{"Stop":[]}}"#, "as it was")
  }

  @Test func test_aSliceOfData_isSplicedAsTheWholeWouldBe() throws {
    let blob = Data("0123456789{\"a\":1}".utf8)

    let change = try HookFile.adding(Data(entry.utf8), to: blob[10...], event: "Stop")

    #expect(string(change.data).hasPrefix("{\"a\":1,"), "\(string(change.data))")
  }

  @Test func test_aFileThatWouldGrowOverTheLimit_isRefused() {
    let filler = String(repeating: "x", count: (1 << 20) - 20)

    #expect(throws: HookFile.Refusal.self, "it could not be taken out again") {
      try add("{\"a\":\"" + filler + "\"}")
    }
  }
}
