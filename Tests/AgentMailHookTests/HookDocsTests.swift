import AgentMailHook
import Foundation
import Testing

private func document() throws -> String {
  var root = URL(fileURLWithPath: #filePath)
  for _ in 0..<3 { root.deleteLastPathComponent() }
  return try String(
    contentsOf: root.appendingPathComponent("docs/agent-mail/hooks.md"), encoding: .utf8)
}

private func blocks(_ language: String) throws -> [String] {
  let parts = try document().components(separatedBy: "```")
  return stride(from: 1, to: parts.count, by: 2).compactMap {
    parts[$0].hasPrefix("\(language)\n") ? String(parts[$0].dropFirst(language.count + 1)) : nil
  }
}

/// The words of a command line that quotes with single quotes only.
private func words(_ line: String) -> [String] {
  var found: [String] = []
  var word = ""
  var quoted = false
  for character in line {
    if character == "'" {
      quoted.toggle()
    } else if character == " ", !quoted {
      if !word.isEmpty { found.append(word) }
      word = ""
    } else {
      word.append(character)
    }
  }
  return word.isEmpty ? found : found + [word]
}

/// Our side of the hand-added entries: each parses and calls a command line the program takes.
/// Whether a client reads them so is the manual check the document lists.
struct HookDocsTests {
  private struct Entry: Decodable {
    let type: String
    let command: String
    let args: [String]?
    let timeout: Int
  }

  private struct Matcher: Decodable { let hooks: [Entry] }
  private struct Settings: Decodable { let hooks: [String: [Matcher]] }

  @Test func test_everyEntry_runsStopWithArgumentsTheProgramTakes() throws {
    #expect(try !document().contains("/path/to/"), "the placeholder the other guides use")
    let entries = try blocks("json").map {
      try JSONDecoder().decode(
        Settings.self, from: Data($0.replacingOccurrences(of: "<home>", with: "/h").utf8))
    }
    var clients: [ClientKind] = []
    for settings in entries {
      #expect(Array(settings.hooks.keys) == ["Stop"], "only the end of a turn")
      for entry in settings.hooks.values.flatMap({ $0 }).flatMap(\.hooks) {
        let line = entry.args.map { [entry.command] + $0 } ?? words(entry.command)
        #expect(entry.type == "command" && line[0].hasSuffix("/mail-hook"), "\(line)")
        #expect(entry.timeout == 10, "seconds")
        let parsed = try HookArguments.parse(Array(line.dropFirst()))
        #expect(parsed.command == .stop, "\(line)")
        clients.append(parsed.client)
      }
    }
    #expect(Set(clients) == Set(ClientKind.allCases), "one entry per client")
  }

  @Test func test_everyShownCommand_isAccepted() throws {
    let lines = try blocks("bash").flatMap {
      $0.replacingOccurrences(of: "<home>", with: "/h")
        .replacingOccurrences(of: "\\\n", with: " ").split(separator: "\n").map(String.init)
    }
    let ours = lines.filter { $0.contains("mail-hook'") }
    for line in ours {
      let arguments = Array(words(line).dropFirst())
      if arguments != ["--version"] {
        _ = try HookArguments.parse(arguments.filter { !$0.isEmpty })
      }
    }
    #expect(ours.count >= 4, "bind twice, check, unbind: \(ours)")
  }

  @Test func test_theLedgerRow_statesTheLimitInForce() throws {
    let row = "| ledger of handled mail | \(HookLimits.ledgerBytes / 1_048_576) MiB |"

    #expect(try document().contains(row), "\(row)")
  }

  @Test(arguments: [
    "\(HookLimits.blocksPerHour) an hour", "\(HookLimits.blocksPerDay) a day", "3 seconds",
    "0.8 s", "1.2 s", "1 MiB", "8 MiB", "4 MiB", "256 KiB", "14 days",
  ])
  func test_theDocumentListsTheLimit(text: String) throws {
    #expect(try document().contains(text), "\(text)")
  }
}
