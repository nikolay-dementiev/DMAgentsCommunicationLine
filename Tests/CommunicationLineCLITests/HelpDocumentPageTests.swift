import CommunicationLineCLI
import Foundation
import Testing

/// The page of the help document is the document `help --json` prints, in both directions.
struct HelpDocumentPageTests {
  private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

  private func page(_ path: String = "docs/help-document.md") throws -> String {
    try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
  }

  private func table(after heading: String, in text: String) throws -> [String] {
    let section = try #require(
      text.components(separatedBy: heading).dropFirst().first?.components(separatedBy: "\n## ")
        .first, "the section \(heading) exists")
    return section.split(separator: "\n").compactMap { line -> String? in
      guard line.hasPrefix("| `"), let end = line.dropFirst(3).firstIndex(of: "`") else {
        return nil
      }
      return String(line.dropFirst(3)[..<end])
    }
  }

  private func paths(of value: Any, prefix: String, into found: inout Set<String>) {
    if let object = value as? [String: Any] {
      for (key, inner) in object {
        let name = prefix.isEmpty ? key : "\(prefix).\(key)"
        found.insert(name)
        paths(of: inner, prefix: name, into: &found)
      }
    } else if let items = value as? [Any] {
      for item in items where item is [String: Any] {
        paths(of: item, prefix: prefix + "[]", into: &found)
      }
    }
  }

  @Test func test_theTableAndTheDocument_nameTheSameFields_inBothDirections() throws {
    let harness = CLIHarness()
    #expect(harness.run(["help", "--json"]) == 0, "the document is printed")
    let object = try JSONSerialization.jsonObject(with: Data(harness.standardOutput.utf8))
    var found: Set<String> = []
    paths(of: object, prefix: "", into: &found)

    let documented = Set(try table(after: "## The document", in: try page()))

    #expect(
      found.subtracting(documented).isEmpty,
      "every field of the document is in the table: \(found.subtracting(documented))")
    #expect(
      documented.subtracting(found).isEmpty,
      "every field of the table is in the document: \(documented.subtracting(found))")
  }

  @Test func test_theDocumentsTable_namesEveryDocumentTheCatalogNames_andNothingElse() throws {
    let documented = Set(try table(after: "## The documents the commands print", in: try page()))

    let named = Set(CommandSpecs.all.compactMap(\.document))

    #expect(documented == named, "the table and the catalog name the same documents")
  }

  @Test func test_theFormsTable_andTheJSONPage_sayWhatHelpJSONDoes() throws {
    let text = try page()
    let json = try page("docs/json.md")

    for form in ["help --json", "--help --json", "<words> --help --json", "help <words> --json"] {
      #expect(text.contains("commline \(form)"), "the page shows the form \(form)")
    }
    #expect(json.contains("(help-document.md)"), "json.md links the help document")
    #expect(
      json.contains("Up to 0.1 a `--json` beside `--help` was ignored"), "the changed contract")
  }

  @Test func test_withoutJSON_theTextHelpIsUnchanged_bytesAreTheCatalogText() {
    let first = CLIHarness()
    let second = CLIHarness()
    _ = first.run(["--help"])
    _ = second.run(["help"])

    #expect(first.standardOutput == second.standardOutput, "--help and help agree")
    #expect(
      first.standardOutput.hasPrefix(
        "commline: mail between agent sessions, through a local service.\n"),
      "the text starts as it always did")
    #expect(
      first.standardOutput.contains("\nExit statuses:\n  0  success\n"), "and keeps its exit table")
  }
}
