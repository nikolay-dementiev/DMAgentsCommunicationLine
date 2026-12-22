import CommunicationLineCLI
import CommunicationLineSetup
import Foundation
import Testing

/// A world whose plan names one instruction file and was applied.
private struct Linkable {
  let world: ApplyWorld
  let file: String

  init(answer: String = "y") throws {
    world = try ApplyWorld(answer: answer)
    file = world.home + "/work/CLAUDE.local.md"
    try FileManager.default.createDirectory(
      atPath: world.home + "/work", withIntermediateDirectories: true)
    _ = try world.plan(instructionFile: file)
  }

  func link(_ extra: [String] = []) throws -> Int32 {
    try world.run(["setup", "link", "--plan", world.root + "/plan.json"] + extra)
  }

  /// The object of the last line of standard output.
  func document() throws -> [String: Any] {
    let line = try #require(world.output.split(separator: "\n").last, "an answer")
    return try #require(
      try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], "one object")
  }
}

struct SetupLinkCommandTests {
  @Test func test_json_saysWhatWasWritten_andThenThatItIsDone() throws {
    let linkable = try Linkable()
    #expect(try linkable.world.apply() == 0, "applied: \(linkable.world.errors)")

    #expect(try linkable.link(["--json"]) == 0, "linked: \(linkable.world.errors)")
    let linked = try linkable.document()
    #expect(linked["version"] as? Int == 1, "the version of the document")
    #expect(linked["result"] as? String == "linked", "what happened")
    #expect(linked["written"] as? [String] == [linkable.file], "the files")

    #expect(try linkable.link(["--json"]) == 0, "a second run")
    let again = try linkable.document()
    #expect(again["result"] as? String == "already_linked", "nothing left to add")
    #expect(again["written"] as? [String] == [], "and nothing written")
  }

  @Test func test_json_withPrint_holdsTheLinesAndWritesNothing() throws {
    let linkable = try Linkable()
    #expect(try linkable.world.apply() == 0, "applied: \(linkable.world.errors)")

    #expect(try linkable.link(["--print", "--json"]) == 0, "printed: \(linkable.world.errors)")

    let printed = try linkable.document()
    #expect(printed["result"] as? String == "printed", "what happened")
    let lines = try #require(printed["lines"] as? [String], "the text to paste")
    #expect(lines.contains("<!-- commline-mail:begin -->"), "with the section")
    #expect(!FileManager.default.fileExists(atPath: linkable.file), "no file was made")
  }

  @Test func test_json_ofARefusal_namesTheReason() throws {
    let linkable = try Linkable()

    #expect(try linkable.link(["--json"]) == 15, "the plan was not applied")

    let refused = try #require(
      try JSONSerialization.jsonObject(with: Data(linkable.world.errors.utf8)) as? [String: Any],
      "one object")
    let error = try #require(refused["error"] as? [String: Any], "the error")
    #expect(error["code"] as? String == "apply_refused", "the code of the contract")
    #expect(error["reason"] as? String == "not_applied", "and why")
  }

  @Test func test_invisibleCharacters_areShownOnTheScreen() {
    let hidden: [UInt32] = [
      0x061C, 0x180E, 0x200B, 0x200C, 0x200D, 0x200E, 0x200F, 0x2060, 0xFEFF,
    ]
    let name = String(String.UnicodeScalarView(hidden.compactMap(Unicode.Scalar.init)))
    var output = ""
    let status = CommandRunner(
      connect: { _ in FakeConnection() }, tokenReader: TokenReader(standardInput: { nil }),
      standardOutput: { output += $0 }, standardError: { output += $0 },
      host: FakeHost(result: .failure(ApplyRefused(code: "target_linked", reason: "/a\(name)")))
    ).run(["setup", "link", "--plan", "/p.json"])

    #expect(status == 15, "refused")
    for value in hidden {
      #expect(
        output.contains("\\u{" + String(value, radix: 16) + "}"), "U+\(value) is written out")
    }
  }
}
