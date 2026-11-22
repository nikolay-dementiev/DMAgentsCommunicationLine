import CommunicationLineCLI
import Foundation
import Testing

/// The README has one example for every command of the catalog, and a `--json` example for every
/// command that takes `--json`. The list of commands comes from the catalog, not from help text.
struct ReadmeCommandsTests {
  private static let heading = "## The `commline` command"

  private func section() throws -> [String] {
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let text = try String(
      contentsOf: root.appendingPathComponent("README.md"), encoding: .utf8)
    let lines = text.components(separatedBy: "\n")
    let start = try #require(
      lines.firstIndex(of: Self.heading), "README.md has the section \(Self.heading)")
    let end = lines[(start + 1)...].firstIndex { $0.hasPrefix("## ") } ?? lines.count
    return Array(lines[start..<end])
  }

  /// The command an example line runs: the longest command whose words follow `commline`.
  private func command(of line: String) -> CommandSpec? {
    let tokens = line.split(separator: " ").map(String.init)
    guard tokens.first == "commline" else { return nil }
    let rest = Array(tokens.dropFirst())
    return CommandSpecs.all.filter { rest.starts(with: $0.words) }
      .max { $0.words.count < $1.words.count }
  }

  @Test func test_everyCommand_hasAnExample_andAJSONExampleWhereItTakesJSON() throws {
    let lines = try section()

    for spec in CommandSpecs.all {
      let name = spec.words.joined(separator: " ")
      let examples = lines.enumerated().filter { command(of: $0.element)?.words == spec.words }
      #expect(!examples.isEmpty, "the README has an example that starts with commline \(name)")
      if spec.takesJSON {
        #expect(
          examples.contains { $0.element.contains(" --json") },
          "commline \(name) takes --json, so the README shows its --json form")
      } else {
        #expect(
          examples.contains { lines[$0.offset + 1].contains("no JSON form yet") },
          "commline \(name) has no JSON form, and the README says so after its example")
      }
    }
  }

  @Test func test_everyExample_isAValidCommandLine() throws {
    let placeholder = try Regex("<[^>]+>")
    for line in try section() where command(of: line) != nil {
      let words = line.replacing(placeholder) { _ in "x" }
        .split(separator: " ").dropFirst().map {
          $0.trimmingCharacters(in: .init(charactersIn: "\""))
        }
      let harness = CLIHarness()
      _ = harness.run(words)
      for fault in [
        "is required", "give exactly one", "unknown option", "does not apply", "usage:",
      ] {
        #expect(
          !harness.standardError.contains(fault),
          "the README example \(line) is a valid command line (\(fault)): \(harness.standardError)")
      }
    }
  }

  @Test func test_theVersionAndTheHelp_areInTheSection() throws {
    let text = try section().joined(separator: "\n")

    #expect(text.contains("commline --version"), "the section names --version")
    #expect(text.contains("commline --help"), "the section shows commline --help")
    #expect(text.contains("commline <command> --help"), "and the help of one command")
    #expect(text.contains("docs/cli.md"), "and links the reference")
  }

  @Test func test_theExamples_useNoRealPath() throws {
    let text = try section().joined(separator: "\n")

    #expect(
      !text.contains("/" + "Users/") && !text.contains("/" + "tmp/"), "placeholders, not real paths"
    )
  }
}
