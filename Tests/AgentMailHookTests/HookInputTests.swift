import AgentMailHook
import Foundation
import Testing

private let claude: [String: String] = [
  "hook_event_name": #""Stop""#, "session_id": #""s-1""#, "cwd": #""/a""#,
  "transcript_path": #""/t.jsonl""#, "stop_hook_active": "false",
]

private func json(_ fields: [String: String]) -> Data {
  let body = fields.sorted { $0.key < $1.key }.map { "\"\($0.key)\":\($0.value)" }
  return Data("{\(body.joined(separator: ","))}".utf8)
}

private func changed(_ key: String, _ value: String?) -> Data {
  var fields = claude
  fields[key] = value
  return json(fields)
}

struct HookInputTests {
  @Test func test_stopInput_ofBothClients_isRead() throws {
    let expected = HookInput(sessionID: "s-1", directory: "/a", stopHookActive: false)

    let finished = SessionFacts(end: "finished", background: "unknown", permissions: "unknown")
    #expect(
      try HookInput.stop(json(claude), client: .claudeCode)
        == HookInput(sessionID: "s-1", directory: "/a", stopHookActive: false, facts: finished),
      "Claude Code")
    #expect(
      try HookInput.stop(changed("transcript_path", "null"), client: .codex) == expected,
      "Codex may have no transcript")
  }

  @Test(arguments: ["\"false\"", "0", "null", "true"])
  func test_anythingButFalse_countsAsAnActiveStopHook(value: String) throws {
    let input = try HookInput.stop(changed("stop_hook_active", value), client: .claudeCode)

    #expect(input.stopHookActive != false, "\(value)")
  }

  @Test func test_codexWithoutTheField_countsAsActive() throws {
    let input = try HookInput.stop(changed("stop_hook_active", nil), client: .codex)

    #expect(input.stopHookActive == nil, "no field, no block")
  }

  @Test(arguments: [
    "hook_event_name", "session_id", "cwd", "transcript_path", "stop_hook_active",
  ])
  func test_claudeInput_withoutOneOfItsFields_isRefused(key: String) {
    #expect(throws: (any Error).self) {
      try HookInput.stop(changed(key, nil), client: .claudeCode)
    }
  }

  @Test(arguments: ["cursor_version", "conversation_id", "workspace_roots"])
  func test_inputThatCarriesAnotherClientsField_isRefused(key: String) {
    for client in ClientKind.allCases {
      #expect(throws: (any Error).self) {
        try HookInput.stop(changed(key, "\"x\""), client: client)
      }
    }
  }

  @Test(arguments: [
    ("hook_event_name", #""SessionEnd""#), ("session_id", #""""#), ("session_id", "7"),
    ("session_id", #""a\u0001""#), ("cwd", #""relative""#), ("cwd", "null"),
  ])
  func test_wrongValue_isRefused(key: String, value: String) {
    #expect(throws: (any Error).self) {
      try HookInput.stop(changed(key, value), client: .claudeCode)
    }
  }

  @Test(arguments: ["", "[1]", "{", "\"Stop\""])
  func test_whatIsNotAnObject_isRefused(text: String) {
    #expect(throws: (any Error).self) {
      try HookInput.stop(Data(text.utf8), client: .claudeCode)
    }
  }

  @Test func test_aRefusal_namesNoInputValue() {
    let secret = "SENTINEL-7f3a"
    do {
      _ = try HookInput.stop(changed("cwd", "\"\(secret)\""), client: .claudeCode)
      Issue.record("accepted")
    } catch {
      #expect(!"\(error)".contains(secret), "\(error)")
    }
  }
}

struct BoundedInputTests {
  private func pipe(_ text: String) throws -> Int32 {
    let pipe = Pipe()
    try pipe.fileHandleForWriting.write(contentsOf: Data(text.utf8))
    try pipe.fileHandleForWriting.close()
    return dup(pipe.fileHandleForReading.fileDescriptor)
  }

  @Test func test_read_returnsEverythingUpToTheLimit() throws {
    let descriptor = try pipe("12345")
    defer { close(descriptor) }

    #expect(try BoundedInput.read(descriptor, limit: 5) == Data("12345".utf8), "at the limit")
  }

  @Test func test_read_overTheLimit_throws() throws {
    let descriptor = try pipe("123456")
    defer { close(descriptor) }

    #expect(throws: (any Error).self) { try BoundedInput.read(descriptor, limit: 5) }
  }

  @Test func test_read_ofABadDescriptor_throws() {
    #expect(throws: (any Error).self) { try BoundedInput.read(-1, limit: 5) }
  }
}
