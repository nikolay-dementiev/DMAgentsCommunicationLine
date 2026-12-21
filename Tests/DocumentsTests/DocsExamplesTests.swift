import AgentMailCLI
import AgentMailHook
import AgentMailKit
import AgentMailTestSupport
import AgentMailWake
import AgentMailWakeState
import CommunicationLineCLI
import Foundation
import Testing

/// One command line that a document shows a reader to type.
struct Example: CustomStringConvertible {
  let file: String
  let line: Int
  let words: [String]
  var program: String { (words.first.map { ($0 as NSString).lastPathComponent }) ?? "" }
  var arguments: [String] { Array(words.dropFirst()) }
  var description: String { "\(file):\(line): \(words.joined(separator: " "))" }
}

enum Examples {
  static let programs: Set<String> = [
    "commline", "agent-mail", "mail-settings", "mail-flip", "mail-status", "mail-retire",
    "mail-hook", "mail-wake",
  ]

  /// Every line of a fenced block of a document that starts with one of the programs. A usage
  /// synopsis (square brackets, an alternative with a bar) is a description, not an example.
  static func all() throws -> [Example] {
    var found: [Example] = []
    for path in try Repository.documents() {
      let lines = try Repository.text(path).components(separatedBy: "\n")
      var inBlock = false
      var language = ""
      var pending = ""
      var pendingLine = 0
      for (index, raw) in lines.enumerated() {
        if raw.hasPrefix("```") {
          inBlock.toggle()
          language = inBlock ? String(raw.dropFirst(3)) : ""
          pending = ""
          continue
        }
        guard inBlock, ["", "bash", "sh"].contains(language) else { continue }
        var text = pending + raw.trimmingCharacters(in: .whitespaces)
        if pending.isEmpty { pendingLine = index + 1 }
        if text.hasSuffix("\\") {
          pending = String(text.dropLast()) + " "
          continue
        }
        pending = ""
        if text.hasPrefix("$ ") { text = String(text.dropFirst(2)) }
        if let comment = text.range(of: " # ") { text = String(text[..<comment.lowerBound]) }
        if text.contains("...") { continue }
        if text.hasPrefix("#") || text.contains("[") || text.contains("]") { continue }
        if text.contains("|") && !text.hasPrefix("printf") && !text.hasPrefix("echo") { continue }
        if let bar = text.range(of: " | ", options: .backwards),
          text[..<bar.lowerBound].hasPrefix("printf") || text[..<bar.lowerBound].hasPrefix("echo")
        {
          text = String(text[bar.upperBound...])
        }
        let words = tokens(of: fill(text))
        guard let first = words.first,
          programs.contains((first as NSString).lastPathComponent)
        else { continue }
        found.append(Example(file: path, line: pendingLine, words: words))
      }
    }
    return found
  }

  /// A placeholder in angle brackets becomes a plain word; `<home>` an absolute folder.
  static func fill(_ line: String) -> String {
    line.replacingOccurrences(of: "<home>", with: "/demo")
      .replacingOccurrences(of: "<[^>]*>", with: "x", options: .regularExpression)
  }

  /// Words of a shell line: single and double quotes, a backslash before a space, `$HOME`,
  /// `$STORE` and `~` expanded to fixed values, and a `<placeholder>` made a plain word.
  static func tokens(of line: String) -> [String] {
    var words: [String] = []
    var word = ""
    var quote: Character?
    var escaped = false
    var started = false
    for character in line {
      if escaped {
        word.append(character)
        escaped = false
        continue
      }
      if character == "\\", quote != "'" {
        escaped = true
        started = true
      } else if let open = quote {
        if character == open { quote = nil } else { word.append(character) }
      } else if character == "'" || character == "\"" {
        quote = character
        started = true
      } else if character == " " {
        if started { words.append(word) }
        word = ""
        started = false
      } else {
        word.append(character)
        started = true
      }
    }
    if started { words.append(word) }
    return words.map { expand($0) }
  }

  private static func expand(_ word: String) -> String {
    var text = word.replacingOccurrences(of: "$HOME", with: "/demo")
      .replacingOccurrences(of: "$STORE", with: "/demo/store")
    if text.hasPrefix("~") { text = "/demo" + text.dropFirst() }
    return text
  }
}

/// Every example command of every document, taken by the parser or the catalog of its own program.
struct DocsExamplesTests {
  @Test func test_theDocumentsHoldExamplesOfEveryProgramThatTakesCommands() throws {
    let found = Set(try Examples.all().map(\.program))

    #expect(
      found.isSuperset(of: ["commline", "agent-mail", "mail-hook", "mail-wake"]),
      "the check looks at the programs the documents show: \(found)")
  }

  /// Pages whose JSON blocks hold placeholders or fragments that no parser can take; their other
  /// blocks are checked as everywhere.
  private static let pagesWithJSONFragments: Set<String> = ["docs/service.md"]

  /// A fenced block that no test reads is a block that can drift. Every page holds only blocks a
  /// test reads: shell lines (the examples) and JSON (parsed here). A new page is checked at once.
  @Test func test_everyFencedBlockOfEveryPage_isShellOrJSON_andJSONParses() throws {
    var unread: [String] = []
    for path in try Repository.documents() {
      let parts = try Repository.text(path).components(separatedBy: "```")
      for (index, part) in stride(from: 1, to: parts.count, by: 2).map({ ($0, parts[$0]) }) {
        let language = String(part.prefix { $0 != "\n" })
        guard ["", "bash", "sh", "json"].contains(language) else {
          unread.append("\(path) block \(index / 2 + 1): \(language)")
          continue
        }
        if language == "json", !Self.pagesWithJSONFragments.contains(path) {
          let body = Data(part.dropFirst(language.count + 1).utf8)
          do { _ = try JSONSerialization.jsonObject(with: body) } catch {
            unread.append("\(path) block \(index / 2 + 1): not JSON")
          }
        }
      }
    }

    #expect(unread == [], "no block that nothing reads: \(unread)")
  }

  @Test func test_everyExampleOfCommline_isACommandOfTheCatalogWithItsOptions() throws {
    var wrong: [String] = []
    for example in try Examples.all() where example.program == "commline" {
      if let fault = Self.catalogFault(of: example.arguments) {
        wrong.append("\(example): \(fault)")
      }
    }

    #expect(wrong == [], "each example parses: \(wrong)")
  }

  @Test func test_everyExampleOfAgentMail_isTakenByItsParser() throws {
    var wrong: [String] = []
    for example in try Examples.all() where example.program == "agent-mail" {
      do { _ = try ArgumentParser.parse(example.arguments, environment: [:]) } catch {
        wrong.append("\(example): \(error)")
      }
    }

    #expect(wrong == [], "each example parses: \(wrong)")
  }

  @Test func test_everyExampleOfMailHook_isTakenByItsParser() throws {
    var wrong: [String] = []
    for example in try Examples.all() where example.program == "mail-hook" {
      do { _ = try HookArguments.parse(example.arguments) } catch {
        wrong.append("\(example): \(error)")
      }
    }

    #expect(wrong == [], "each example parses: \(wrong)")
  }

  @Test func test_everyExampleOfAKitTool_isNotAUsageError() async throws {
    let folder = TemporaryFolder()
    let tools: [String: KitTool] = [
      "mail-settings": .settings, "mail-flip": .flip, "mail-status": .status,
      "mail-retire": .retire,
    ]
    var wrong: [String] = []
    for example in try Examples.all() {
      guard let tool = tools[example.program] else { continue }
      // A folder of its own without a master: a valid command line stops there and changes nothing.
      let status = await KitMain.run(
        tool: tool, arguments: example.arguments + ["--settings-dir", folder.path])
      if status == 2 { wrong.append("\(example)") }
    }

    #expect(wrong == [], "no example is a usage error: \(wrong)")
  }

  @Test func test_everyExampleOfMailWake_isNotAUsageError() async throws {
    var wrong: [String] = []
    for example in try Examples.all() where example.program == "mail-wake" {
      let folder = TemporaryFolder()
      let master = try MasterFile.parse(Data(#"{"version":1,"families":{},"agents":{}}"#.utf8))
      let app = WakeApp(
        WakeAppDependencies(
          paths: WakePaths(home: folder.path), now: { Date() }, notifier: Silent(),
          loadMaster: { master }, runLoop: { 0 }))
      if await app.run(example.arguments).status == 2 { wrong.append("\(example)") }
    }

    #expect(wrong == [], "no example is a usage error: \(wrong)")
  }

  private struct Silent: Notifier {
    func allowedSince(_ date: Date) -> Bool { false }

    func show(_ notice: WakeNotice) async -> NotifyOutcome { .shown }
  }

  /// Why the arguments are not a command of the catalog, or nil.
  static func catalogFault(of arguments: [String]) -> String? {
    var best: CommandSpec?
    for spec in CommandSpecs.all where arguments.starts(with: spec.words) {
      if best == nil || spec.words.count > best?.words.count ?? 0 { best = spec }
    }
    // Help is answered before the catalog is read.
    if arguments.first == "help" || arguments.contains("--help") { return nil }
    guard let spec = best else { return "no such command" }
    let known = spec.options + (spec.takesGlobalOptions ? CommandSpecs.globalOptions : [])
    var rest = arguments.dropFirst(spec.words.count)
    var given: Set<String> = []
    var positionals = 0
    while let next = rest.first {
      rest = rest.dropFirst()
      guard next.hasPrefix("--") else {
        positionals += 1
        continue
      }
      let bare = String(next.dropFirst(2))
      let name = bare.split(separator: "=", maxSplits: 1).first.map(String.init) ?? bare
      guard let option = known.first(where: { $0.name == name }) else {
        return "unknown option --\(name)"
      }
      given.insert(name)
      if option.takesValue, !bare.contains("=") {
        guard rest.first != nil else { return "--\(name) needs a value" }
        rest = rest.dropFirst()
      }
    }
    if let missing = known.first(where: { $0.required && !given.contains($0.name) }) {
      return "missing --\(missing.name)"
    }
    if positionals > spec.positionals.count { return "too many arguments" }
    return nil
  }
}
