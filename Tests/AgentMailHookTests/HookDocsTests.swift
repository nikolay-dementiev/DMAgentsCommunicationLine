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
  /// The command lines of every entry in a JSON block, per event, whatever the client's shape:
  /// `command` with `args`, a shell line in `command`, or `bash`.
  private struct NoHooks: Error {}

  private func entries(_ text: String) throws -> [(event: String, line: [String], timeout: Int)] {
    guard let root = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
      let hooks = root["hooks"] as? [String: Any]
    else { throw NoHooks() }
    var found: [(String, [String], Int)] = []
    for (event, value) in hooks {
      let groups = value as? [[String: Any]] ?? []
      let flat = groups.flatMap { ($0["hooks"] as? [[String: Any]]) ?? [$0] }
      for entry in flat {
        let timeout = (entry["timeout"] ?? entry["timeoutSec"]) as? Int ?? -1
        let line: [String]
        if let command = entry["command"] as? String {
          line = (entry["args"] as? [String]).map { [command] + $0 } ?? words(command)
        } else if let bash = entry["bash"] as? String {
          line = words(bash)
        } else {
          line = []
        }
        found.append((event, line, timeout))
      }
    }
    return found
  }

  @Test func test_everyEntry_runsAnEventWithArgumentsTheProgramTakes() throws {
    #expect(try !document().contains("/path/to/"), "the placeholder the other guides use")
    var seen: [ClientKind: Set<HookArguments.Command>] = [:]
    for block in try blocks("json") {
      let text = block.replacingOccurrences(of: "<home>", with: "/h")
      for (event, line, timeout) in try entries(text) {
        #expect(line.first?.hasSuffix("/mail-hook") == true, "\(event): \(line)")
        let parsed = try HookArguments.parse(Array(line.dropFirst()))
        #expect(parsed.command.isHookEvent, "\(event): \(line)")
        let limit = [.stop: 10, .sessionEnd: 2, .turnEnded: 2][parsed.command] ?? 5
        #expect(timeout >= 2 && timeout <= max(limit, 5), "\(event) timeout \(timeout)")
        seen[parsed.client, default: []].insert(parsed.command)
      }
    }
    #expect(Set(seen.keys) == Set(ClientKind.allCases), "one entry per client")
    for (client, commands) in seen {
      var wanted: Set<HookArguments.Command> = [.stop, .sessionStart, .prompt, .sessionEnd]
      if client == .claudeCode || client == .codex { wanted.insert(.turnEnded) }
      #expect(commands == wanted, "\(client): its events")
    }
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

  @Test func test_thePresenceLimits_matchTheDocument() throws {
    #expect(HookLimits.presenceTimeout == .milliseconds(500), "the 0.5 s of the table")
    #expect(HookLimits.ancestorDepth == 12, "the 12 parents of the text")
    #expect(
      HookLimits.scriptTimeout + HookLimits.channelTimeout + HookLimits.presenceTimeout
        < HookLimits.deadline, "the slow parts fit in the deadline: the longest hold stays true")
  }

  @Test func test_theLedgerRow_statesTheLimitInForce() throws {
    let row = "| ledger of handled mail | \(HookLimits.ledgerBytes / 1_048_576) MiB |"

    #expect(try document().contains(row), "\(row)")
  }

  @Test(arguments: [
    "\(HookLimits.blocksPerHour) an hour", "\(HookLimits.blocksPerDay) a day", "3 seconds",
    "0.8 s", "1.2 s", "0.5 s", "1 MiB", "8 MiB", "4 MiB", "256 KiB", "14 days",
  ])
  func test_theDocumentListsTheLimit(text: String) throws {
    #expect(try document().contains(text), "\(text)")
  }
}
