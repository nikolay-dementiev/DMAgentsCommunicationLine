import CommunicationLineCLI
import Foundation
import Testing

/// `docs/cli.md` is written by hand, so it is held against the catalog of the program.
struct CommandReferenceTests {
  /// The options of every service command, which no row repeats, each with the heading of the
  /// section that describes it; nil is the introduction. `help` is taken by the parser and is not
  /// listed in the catalog. A host command declares its own options, so its row names them all.
  private static let commonOptions: [String: String?] = [
    "store": nil, "socket": nil, "token-file": "## The token", "json": "## Output",
    "help": "## Help",
  ]

  /// The lines under a heading of the second level, or those before the first one.
  private func section(_ heading: String?, in file: String = "docs/cli.md") throws -> [String] {
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let text = try String(
      contentsOf: root.appendingPathComponent(file), encoding: .utf8)
    let lines = text.components(separatedBy: "\n")
    var start = 0
    if let heading {
      start =
        try #require(lines.firstIndex(of: heading), "\(file) has the section \(heading)") + 1
    }
    let end = lines[start...].firstIndex { $0.hasPrefix("## ") } ?? lines.count
    return Array(lines[start..<end])
  }

  /// The rows of both command tables: the commands the first cell names, and the whole row. A cell
  /// may name several commands, each in its own backticks, with their arguments.
  private func commandRows() throws -> [(commands: [[String]], text: String)] {
    let lines = try section("## Commands") + section("## Host commands")
    return lines.filter { $0.hasPrefix("| `") }.map { line in
      let end = line.range(of: " | ")?.lowerBound ?? line.endIndex
      let spans = line[..<end].split(separator: "`", omittingEmptySubsequences: false)
      let commands = spans.enumerated().filter { $0.offset % 2 == 1 }.map { span in
        Array(
          span.element.split(separator: " ").map(String.init)
            .prefix { !$0.hasPrefix("<") && !$0.hasPrefix("--") })
      }
      return (commands, line)
    }
  }

  /// Whether the text names `--option` itself, not a longer option that begins like it.
  private func names(_ text: String, _ option: String) throws -> Bool {
    text.contains(try Regex("--\(option)(?![a-z0-9-])"))
  }

  @Test func test_everyCommand_hasItsRow_withEveryOptionOfItsOwn() throws {
    let rows = try commandRows()

    for spec in CommandSpecs.all {
      let name = spec.words.joined(separator: " ")
      let own = rows.filter { $0.commands.contains(spec.words) }
      #expect(!own.isEmpty, "docs/cli.md has a row for the command \(name)")
      guard !own.isEmpty else { continue }
      for option in spec.options {
        let named = try own.contains { try names($0.text, option.name) }
        #expect(named, "the row of \(name) names --\(option.name)")
      }
    }
  }

  /// Every option a row names belongs to a command of that row, or is a global option. A row that
  /// carries the text of another command's option fails here.
  @Test func test_everyOptionARowNames_belongsToACommandOfTheRow() throws {
    let rows = try commandRows()
    let global = Set(CommandSpecs.globalOptions.map(\.name))
    let named = try Regex("--[a-z][a-z0-9-]*")

    for row in rows {
      let own = Set(
        CommandSpecs.all.filter { row.commands.contains($0.words) }.flatMap(\.options).map(\.name))
      for match in row.text.matches(of: named) {
        let option = String(row.text[match.range].dropFirst(2))
        #expect(
          own.contains(option) || global.contains(option),
          "the row \(row.commands) names --\(option), which none of its commands takes")
      }
    }
  }

  /// The case name as words. `protocolError` carries a suffix only because `protocol` is a
  /// keyword.
  private func name(of status: CommandExitStatus) -> String {
    if status == .protocolError { return "protocol" }
    return String(describing: status).reduce(into: "") { name, letter in
      if letter.isUppercase { name += " " }
      name += letter.lowercased()
    }
  }

  @Test func test_theExitTable_listsEveryStatusOnce_withItsName() throws {
    let lines = try section("## commline", in: "docs/exit-codes.md")
    let header = try #require(
      lines.firstIndex(of: "| Status | Name | Meaning |"), "the section has the status table")

    // The line after the header only separates it from the rows.
    let listed = lines[(header + 2)...].prefix { $0.hasPrefix("|") }.map { line in
      line.split(separator: "|").prefix(2).map { $0.trimmingCharacters(in: .whitespaces) }
        .joined(separator: " ")
    }
    let declared = CommandExitStatus.allCases.map { "\($0.rawValue) \(name(of: $0))" }

    #expect(
      listed.sorted() == declared.sorted(),
      "the table lists each status of the program once, with its number and name")
  }

  @Test func test_everyCommonOption_isDescribedInItsSection() throws {
    for option in CommandSpecs.globalOptions {
      #expect(
        Self.commonOptions.keys.contains(option.name),
        "this test says which section describes the global option --\(option.name)")
    }
    for (option, heading) in Self.commonOptions {
      let named = try names(section(heading).joined(separator: "\n"), option)
      #expect(named, "docs/cli.md describes --\(option) in \(heading ?? "its introduction")")
    }
  }
}
