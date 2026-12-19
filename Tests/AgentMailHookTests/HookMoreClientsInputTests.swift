import AgentMailHook
import Foundation
import Testing

private func json(_ fields: [String: String]) -> Data {
  let body = fields.sorted { $0.key < $1.key }.map { "\"\($0.key)\":\($0.value)" }
  return Data("{\(body.joined(separator: ","))}".utf8)
}

private let qwenStop: [String: String] = [
  "hook_event_name": #""Stop""#, "session_id": #""q-1""#, "cwd": #""/a""#,
  "transcript_path": #""/t""#, "stop_hook_active": "false",
]
private let copilotStop: [String: String] = [
  "sessionId": #""c-1""#, "timestamp": "1", "cwd": #""/a""#, "transcriptPath": #""/t""#,
  "stopReason": #""end_turn""#, "stop_hook_active": "false",
]

struct HookMoreClientsInputTests {
  @Test func test_qwenStop_isRead() throws {
    #expect(
      try HookInput.stop(json(qwenStop), client: .qwenCode)
        == HookInput(sessionID: "q-1", directory: "/a", stopHookActive: false),
      "Qwen Code stop input")
  }

  @Test func test_copilotAgentStop_isReadWithItsCamelCaseFields() throws {
    #expect(
      try HookInput.stop(json(copilotStop), client: .copilotCli)
        == HookInput(sessionID: "c-1", directory: "/a", stopHookActive: false),
      "Copilot CLI agentStop input has sessionId and no event name")
  }

  @Test func test_aStopWithoutTheGuardField_countsAsActive() throws {
    var qwen = qwenStop
    qwen["stop_hook_active"] = nil
    var copilot = copilotStop
    copilot["stop_hook_active"] = nil
    #expect(
      try HookInput.stop(json(qwen), client: .qwenCode).stopHookActive == nil, "Qwen: no block")
    #expect(
      try HookInput.stop(json(copilot), client: .copilotCli).stopHookActive == nil,
      "Copilot: no block")
  }

  @Test func test_foreignClientInput_staysSilentForEachDecoder() {
    #expect(throws: (any Error).self, "Copilot input is not Qwen input") {
      try HookInput.stop(json(copilotStop), client: .qwenCode)
    }
    #expect(throws: (any Error).self, "Qwen input is not Copilot input") {
      try HookInput.stop(json(qwenStop), client: .copilotCli)
    }
    #expect(throws: (any Error).self, "a Cursor input is refused") {
      var cursor = copilotStop
      cursor["conversation_id"] = #""x""#
      return try HookInput.stop(json(cursor), client: .copilotCli)
    }
  }

  @Test func test_theOtherEvents_ofBothClients_areRead() throws {
    let qwen = [
      "hook_event_name": #""UserPromptSubmit""#, "session_id": #""q-1""#, "cwd": #""/a""#,
    ]
    let copilot = ["sessionId": #""c-1""#, "cwd": #""/a""#, "prompt": #""SECRET""#]
    #expect(
      try HookInput.event(json(qwen), event: .prompt, client: .qwenCode).sessionID == "q-1",
      "Qwen prompt")
    let read = try HookInput.event(json(copilot), event: .prompt, client: .copilotCli)
    #expect(read.sessionID == "c-1" && !"\(read)".contains("SECRET"), "Copilot prompt")
  }

  @Test func test_neitherClient_isKnownByAProcessName() {
    for client in [ClientKind.qwenCode, .copilotCli] {
      #expect(
        ClientSpec.of(client).executableShapes.isEmpty,
        "\(client): no documented executable, so no presence")
    }
  }
}
