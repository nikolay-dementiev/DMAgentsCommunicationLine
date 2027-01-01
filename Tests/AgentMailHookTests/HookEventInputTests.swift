import AgentMailHook
import Foundation
import Testing

private func json(_ fields: [String: String]) -> Data {
  let body = fields.sorted { $0.key < $1.key }.map { "\"\($0.key)\":\($0.value)" }
  return Data("{\(body.joined(separator: ","))}".utf8)
}

private func input(_ name: String, extra: [String: String] = [:]) -> Data {
  var fields = [
    "hook_event_name": "\"\(name)\"", "session_id": #""s-1""#, "cwd": #""/a""#,
    "transcript_path": #""/t.jsonl""#,
  ]
  fields.merge(extra) { $1 }
  return json(fields)
}

struct HookEventInputTests {
  @Test(arguments: [
    (HookEvent.sessionStart, "SessionStart"), (.prompt, "UserPromptSubmit"),
    (.sessionEnd, "SessionEnd"),
  ])
  func test_eachEvent_ofBothClients_isReadByItsOwnName(event: HookEvent, name: String) throws {
    for client in [ClientKind.claudeCode, .codex] {
      // Only the client that can be woken says more; these inputs say nothing about it.
      let facts =
        client == .claudeCode
        ? SessionFacts(end: nil, background: "unknown", permissions: "unknown") : nil
      let expected = HookInput(
        sessionID: "s-1", directory: "/a", stopHookActive: nil, facts: facts)
      #expect(
        try HookInput.event(input(name), event: event, client: client) == expected,
        "\(client) \(name)")
    }
  }

  @Test func test_anEventForAnotherEvent_isRefused() {
    #expect(throws: (any Error).self, "a prompt input is not a session start") {
      try HookInput.event(input("UserPromptSubmit"), event: .sessionStart, client: .claudeCode)
    }
  }

  @Test func test_thePromptText_isNeverPartOfWhatIsRead() throws {
    let secret = "the-person-typed-this"
    let read = try HookInput.event(
      input("UserPromptSubmit", extra: ["prompt": "\"\(secret)\""]), event: .prompt,
      client: .claudeCode)

    #expect(!"\(read)".contains(secret), "no field of the result holds the prompt")
  }

  @Test(arguments: ["cursor_version", "conversation_id", "workspace_roots"])
  func test_aForeignClientsEventInput_isRefused(key: String) {
    #expect(throws: (any Error).self) {
      try HookInput.event(
        input("SessionStart", extra: [key: "\"x\""]), event: .sessionStart, client: .claudeCode)
    }
  }

  @Test(arguments: ["session_id", "cwd", "hook_event_name"])
  func test_anEventWithoutAField_isRefused(key: String) {
    var fields = [
      "hook_event_name": #""SessionStart""#, "session_id": #""s-1""#, "cwd": #""/a""#,
    ]
    fields[key] = nil
    #expect(throws: (any Error).self, "no \(key)") {
      try HookInput.event(json(fields), event: .sessionStart, client: .codex)
    }
  }

  @Test(arguments: ["-x", "", "a\u{1}b"])
  func test_aSessionIDThatIsNotUsable_isRefused(session: String) {
    let data = input(
      "SessionStart",
      extra: ["session_id": #""\#(session)""#.replacingOccurrences(of: "\u{1}", with: "\\u0001")])
    #expect(throws: (any Error).self, "\(session.debugDescription)") {
      try HookInput.event(data, event: .sessionStart, client: .claudeCode)
    }
  }

  @Test func test_aSessionIDOfManyBytesOneCharacter_orWithAHiddenFormatCharacter_isRefused() {
    let combining = "e" + String(repeating: "\u{301}", count: 150)
    let bidi = "ab\u{202E}cd"
    for session in [combining, bidi] {
      let data = input("SessionStart", extra: ["session_id": "\"\(session)\""])
      #expect(throws: (any Error).self, "\(session.unicodeScalars.count) scalars") {
        try HookInput.event(data, event: .sessionStart, client: .claudeCode)
      }
    }
  }

  @Test func test_aStopWithASessionIDThatLooksLikeAnOption_isRefused() {
    let data = input("Stop", extra: ["session_id": #""-x""#, "stop_hook_active": "false"])
    #expect(throws: (any Error).self, "the stop path shares the check") {
      try HookInput.stop(data, client: .claudeCode)
    }
  }
}
