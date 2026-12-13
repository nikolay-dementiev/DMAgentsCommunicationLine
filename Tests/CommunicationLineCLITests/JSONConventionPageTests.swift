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

  // MARK: - Host commands

  /// The field names of the table under `### <command>` of the section `## Host commands`.
  static func documentedFields(of command: String) throws -> Set<String> {
    let text = try page("json.md")
    let section = try #require(
      text.components(separatedBy: "\n## ").first { $0.hasPrefix("Host commands") },
      "json.md has a section Host commands")
    let part = try #require(
      section.components(separatedBy: "\n### ").first { $0.hasPrefix("`\(command)`") },
      "the section has a part for \(command)")
    var names: Set<String> = []
    for line in part.split(separator: "\n") where line.hasPrefix("| `") {
      let cell = line.split(separator: "|", omittingEmptySubsequences: false)[1]
      names.insert(cell.trimmingCharacters(in: CharacterSet(charactersIn: " `")))
    }
    return names
  }

  @Test func test_theConventionPage_saysTheHostCommandsTakeJSON() throws {
    let page = try Self.page("json.md").split(whereSeparator: \.isWhitespace).joined(separator: " ")

    #expect(
      !page.contains("take no `--json`"), "the four host commands take --json now")
    #expect(
      !page.contains("`wait --until-mail --json` prints the `wait` document of the service"),
      "the waiter is not an exception: its document is the convention's")
    #expect(
      page.contains("control characters, backticks, `@` or `$`"),
      "the invalid_name row names the rule the service applies")
    #expect(
      page.contains("10 times in a row"), "the bound of the waiter is on the page")
  }

  @Test func test_theCommandPage_givesTheStatusesOfAgentAddAndTheWaiterBound() throws {
    let cli = try Self.page("cli.md").split(whereSeparator: \.isWhitespace).joined(separator: " ")

    #expect(cli.contains("### Exit statuses of agent add"), "agent add has its status table")
    #expect(
      cli.contains("ten answers in a row"), "the waiter's bound is on the command page")
  }

  /// The page and section each document is described in, from the table of the help document page.
  private static func documentTargets() throws -> [String: String] {
    var targets: [String: String] = [:]
    for line in try page("help-document.md").split(separator: "\n") where line.hasPrefix("| `") {
      let cells = line.split(separator: "|", omittingEmptySubsequences: false).map {
        $0.trimmingCharacters(in: .whitespaces)
      }
      guard cells.count >= 3, let open = cells[2].range(of: "]("),
        let close = cells[2].range(of: ")", range: open.upperBound..<cells[2].endIndex)
      else { continue }
      targets[cells[1].trimmingCharacters(in: CharacterSet(charactersIn: "`"))] = String(
        cells[2][open.upperBound..<close.lowerBound])
    }
    return targets
  }

  @Test func test_theOpeningParagraph_linksTheDocumentOfEveryCommandThatPrintsOne() throws {
    let text = try Self.page("json.md")
    let paragraph = try #require(
      text.components(separatedBy: "\n## ").first, "json.md has an opening paragraph")
    let targets = try Self.documentTargets()
    var missing: [String] = []

    for spec in CommandSpecs.all {
      guard let document = spec.document else { continue }
      guard let target = targets[document] else {
        missing.append("\(document) (no target on the help document page)")
        continue
      }
      let local = target.hasPrefix("json.md#") ? String(target.dropFirst("json.md".count)) : target
      if !paragraph.contains("(\(local))") { missing.append("\(document) -> \(local)") }
    }

    #expect(
      missing.isEmpty,
      "docs/json.md links the page of each document a command prints; not linked: \(missing)")
  }
}
