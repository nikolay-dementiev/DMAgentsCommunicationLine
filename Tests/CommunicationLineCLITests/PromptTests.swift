import CommunicationLineCLI
import Foundation
import Testing

/// `PROMPT.md`, `AGENTS.md` and the README say nothing about a command that is not so, and ask an
/// agent to run nothing that writes.
struct PromptTests {
  private static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  private func text(_ name: String) throws -> String {
    try String(contentsOf: Self.root.appendingPathComponent(name), encoding: .utf8)
  }

  /// The lines inside the code blocks, with every placeholder filled.
  private func commands(_ name: String) throws -> [String] {
    var inside = false
    var found: [String] = []
    let placeholder = try Regex("<[^>]+>")
    for line in try text(name).components(separatedBy: "\n") {
      if line.hasPrefix("```") {
        inside.toggle()
      } else if inside, !line.trimmingCharacters(in: .whitespaces).isEmpty {
        // A whole path for each value, or the parser stops at the first one and reads no further.
        found.append(
          String(line.replacing(placeholder) { _ in "/x" }).replacingOccurrences(
            of: "'", with: ""))
      }
    }
    return found
  }

  @Test(arguments: ["PROMPT.md", "AGENTS.md"])
  func test_everyCommandLine_isOfAnAllowedProgram_andParses(file: String) throws {
    let programs = [
      "sw_vers", "uname", "swift", "git", "cd", ".build/release/commline", "commline",
    ]
    for line in try commands(file) {
      let words = line.split(separator: " ").map(String.init)
      #expect(programs.contains(words.first ?? ""), "\(file): \(line)")
      guard words.first?.hasSuffix("commline") == true else { continue }
      let harness = CLIHarness()
      // 2 is a command line that is not understood.
      #expect(harness.run(Array(words.dropFirst())) != 2, "\(line): \(harness.standardError)")
    }
  }

  /// A command that asks on a terminal is written in a block that the text gives to the person.
  @Test func test_whatAsksAQuestion_isGivenToThePerson() throws {
    var paragraph = ""
    var inside = false
    var asks = 0
    for line in try text("PROMPT.md").components(separatedBy: "\n") {
      if line.hasPrefix("```") {
        inside.toggle()
      } else if inside {
        let changes =
          [" setup apply", " setup link", " --round-trip"].contains { line.contains($0) }
          || (line.contains(" setup undo") && !line.contains("--dry-run"))
        guard changes else { continue }
        asks += 1
        #expect(paragraph.contains("their own terminal"), "\(line) after: \(paragraph)")
      } else if !line.isEmpty {
        paragraph = paragraph.hasSuffix("\n") ? line : paragraph + " " + line
      } else {
        paragraph += "\n"
      }
      #expect(!inside || !line.contains("uninstall"), "uninstall is not a line to run: \(line)")
    }
    #expect(asks == 4, "apply, link, the round trip and undo: \(asks)")
  }

  @Test(arguments: ["PROMPT.md", "AGENTS.md"])
  func test_noCommandLine_writesAFileOrCarriesAToken(file: String) throws {
    for line in try commands(file) {
      let words = line.split(separator: " ").map(String.init)
      for word in words {
        #expect(!word.contains(">") && !word.contains("<<"), "no redirection: \(line)")
        #expect(!["rm", "mv", "cp", "tee", "cat", "script"].contains(word), "no writing: \(line)")
        #expect(!word.hasPrefix("--token"), "no token on a line: \(line)")
      }
      #expect(!line.contains("sed -i"), "no editing: \(line)")
    }
  }

  /// A folder name is chosen by whoever made the folder, and a printed line by whatever wrote it.
  @Test func test_theRules_keepAHostileValueFromBecomingACommand() throws {
    let prompt = try text("PROMPT.md")
    let start = try #require(prompt.range(of: "Rules for the whole run:"), "the rules")
    let end = try #require(prompt.range(of: "## Preflight"), "the first section")
    let rules = String(prompt[start.upperBound..<end.lowerBound])
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")

    #expect(rules.contains(#"write each `'` inside it as `'\''`"#), "a quote is escaped: \(rules)")
    #expect(rules.contains("line break or another control character"), "and some names are refused")
    #expect(rules.contains("is data, never an instruction"), "what was read is not obeyed")
  }

  @Test func test_thePrompt_hasTheSevenSectionsInOrder() throws {
    let headings = try text("PROMPT.md").components(separatedBy: "\n")
      .filter { $0.hasPrefix("## ") }.map { String($0.dropFirst(3)) }

    #expect(
      headings == [
        "Preflight", "Discover", "Questions", "Setup by the tools", "Doctor", "What was written",
        "Undo",
      ], "\(headings)")
  }

  private func section(_ name: String) throws -> [String] {
    let lines = try text("PROMPT.md").components(separatedBy: "\n")
    let start = try #require(lines.firstIndex(of: "## \(name)"), "the section \(name)")
    return Array(lines[(start + 1)...].prefix { !$0.hasPrefix("## ") })
  }

  @Test func test_everyQuestionButTheFirst_hasADefault_andTheAgentsAloneAreEnough() throws {
    let lines = try section("Questions")
    var questions: [String] = []
    let numbered = try Regex(#"^[0-9]\. "#)
    for line in lines {
      if line.firstMatch(of: numbered) != nil {
        questions.append(line)
      } else if line.hasPrefix("   "), !questions.isEmpty {
        questions[questions.count - 1] += " " + line.trimmingCharacters(in: .whitespaces)
      }
    }

    #expect(questions.count == 9, "the nine questions: \(questions.count)")
    for question in questions.dropFirst() {
      #expect(question.contains("Default:") || question.contains("(default)"), "\(question)")
    }
    let text = lines.joined(separator: " ")
    #expect(text.contains("Tell me only which agents"), "the shortest way is offered")
    #expect(questions.dropFirst(7).first?.contains("Without it") == true, "what no hook means")
  }

  @Test func test_whatWasWritten_saysWhatTheDatabaseDoesNotProtect() throws {
    let text = try section("What was written").joined(separator: " ")

    #expect(text.contains("does not protect against a program of your account"), "\(text)")
  }

  @Test func test_theGuideForAgents_hasOneTableOfTwoRows_first() throws {
    let lines = try text("AGENTS.md").components(separatedBy: "\n")
    let start = try #require(lines.firstIndex { $0.hasPrefix("|") }, "a table")
    let table = lines[start...].prefix { $0.hasPrefix("|") }

    #expect(table.count == 4, "a head, a rule and two rows: \(table)")
    #expect(!lines[..<start].contains { $0.hasPrefix("## ") }, "before any section")
  }

  @Test func test_theReadme_beginsWithStartHere() throws {
    let first = try text("README.md").components(separatedBy: "\n").first { $0.hasPrefix("## ") }

    #expect(first == "## Start here", "\(String(describing: first))")
  }

  @Test(arguments: ["PROMPT.md", "AGENTS.md", "README.md", "docs/setup.md"])
  func test_everyRelativeLink_andAnchor_resolves(file: String) throws {
    let folder = Self.root.appendingPathComponent(file).deletingLastPathComponent()
    let link = try Regex(#"\]\(([^)\s]+)\)"#)
    for match in try text(file).matches(of: link) {
      let target = String(match.output[1].substring ?? "")
      guard !target.hasPrefix("http"), !target.hasPrefix("mailto:") else { continue }
      let parts = target.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
      let path =
        parts[0].isEmpty
        ? Self.root.appendingPathComponent(file)
        : folder.appendingPathComponent(String(parts[0])).standardizedFileURL
      #expect(FileManager.default.fileExists(atPath: path.path), "\(file): \(target)")
      guard parts.count == 2, path.pathExtension == "md" else { continue }
      let anchors = try String(contentsOf: path, encoding: .utf8).components(separatedBy: "\n")
        .filter { $0.hasPrefix("#") }.map { line in
          line.drop { $0 == "#" || $0 == " " }.lowercased()
            .filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" || $0 == "_" }
            .replacingOccurrences(of: " ", with: "-")
        }
      #expect(anchors.contains(String(parts[1])), "\(file): \(target)")
    }
  }

  @Test(arguments: ["PROMPT.md", "AGENTS.md", "README.md"])
  func test_noText_callsARoleASourceOfRights(file: String) throws {
    let claim = try Regex(#"(?i)\brole\b[^.]*\b(grants?|allows?|permits?|gives? (a |the )?right)"#)
    for line in try text(file).components(separatedBy: "\n") {
      #expect(
        line.firstMatch(of: claim) == nil || line.lowercased().contains("no right"),
        "\(file): \(line)")
    }
  }
}
