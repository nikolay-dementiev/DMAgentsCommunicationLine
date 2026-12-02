import CommunicationLineCLI
import CommunicationLineWire
import Foundation
import Testing

/// `docs/json.md` is the one list of the codes of the error document. A code added to the program
/// without a row there fails the build, and so does a row for a code that does not exist.
struct JSONConventionPageTests {
  private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

  private static func page(_ name: String) throws -> String {
    try String(contentsOf: root.appendingPathComponent("docs/" + name), encoding: .utf8)
  }

  /// The rows of the table under `## Error codes`: the code and the exit status of each.
  private static func documentedCodes() throws -> [String: String] {
    let text = try page("json.md")
    let section = text.components(separatedBy: "\n## ").first { $0.hasPrefix("Error codes") }
    let lines = try #require(section, "json.md has a section Error codes").split(separator: "\n")
    var rows: [String: String] = [:]
    for line in lines where line.hasPrefix("| `") {
      let cells = line.split(separator: "|", omittingEmptySubsequences: false).map {
        $0.trimmingCharacters(in: .whitespaces)
      }
      guard cells.count >= 4 else { continue }
      rows[cells[1].trimmingCharacters(in: CharacterSet(charactersIn: "`"))] = cells[2]
    }
    return rows
  }

  @Test func test_everyCodeOfTheCommandLine_hasARowWithItsStatus() throws {
    let rows = try Self.documentedCodes()

    for code in CLIErrorCode.allCases {
      #expect(
        rows[code.rawValue] == String(code.exitStatus.rawValue),
        "\(code.rawValue) has a row with status \(code.exitStatus.rawValue): \(rows[code.rawValue] ?? "none")"
      )
    }
  }

  @Test func test_everyCodeOfTheService_hasARowWithItsStatus() throws {
    let rows = try Self.documentedCodes()

    for code in WireErrorCode.allCases {
      let status = CommandExitStatus(failureClass: code.errorClass).rawValue
      #expect(
        rows[code.rawValue] == String(status),
        "\(code.rawValue) has a row with status \(status): \(rows[code.rawValue] ?? "none")")
    }
  }

  @Test func test_noRowNamesACodeThatDoesNotExist() throws {
    let known = Set(CLIErrorCode.allCases.map(\.rawValue) + WireErrorCode.allCases.map(\.rawValue))

    let unknown = try Self.documentedCodes().keys.filter { !known.contains($0) }

    #expect(unknown.isEmpty, "every row of Error codes names a code of the program: \(unknown)")
  }

  @Test func test_theOutputSectionOfTheCommandLinePage_linksTheConventionAndDropsTheOldClaim()
    throws
  {
    let cli = try Self.page("cli.md")
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")

    #expect(cli.contains("(json.md)"), "cli.md links json.md")
    #expect(
      !cli.contains("There is no `--json` output when the run fails"),
      "a failure under --json is a document now")
    #expect(
      !cli.contains("but not `wait --until-mail`"), "wait --until-mail has a document under --json")
  }

  @Test func test_theAgentDocumentsPage_coversTheWaiter() throws {
    let page = try Self.page("agent-documents.md")
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")

    #expect(
      !page.contains("Not covered by this page: `acknowledge`, `wait --until-mail`"),
      "wait --until-mail is covered by this page")
  }
}
