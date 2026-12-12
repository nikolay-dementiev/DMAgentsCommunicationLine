import AgentMailDomain
import Foundation
import Testing

/// A role goes into a mailbox header, so it may not hold what the header is made of.
@Suite struct HeaderGrammarTests {
  static let unsafeNames = ["A:B", "A[1", "A]1", "A\nB", "A\rB", "A -> B", "A→B"]

  private func document(role: String, peerRole: String) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
      "version": 1, "agent": "a", "family": "f", "mode": "file", "state_dir": "/s",
      "file": [
        "format": "markdown-headers", "mailbox": "/m.md", "role": role, "seen": "/a.seen",
        "lock": "/m.lock",
      ],
      "peers": [["name": "b", "role": peerRole, "mode": "file"]],
    ])
  }

  @Test(arguments: unsafeNames)
  func anOwnRoleThatWouldBreakAHeaderIsRefused(role: String) throws {
    let data = try document(role: role, peerRole: "BETA")
    #expect(throws: SettingsError.self) { try AgentSettings.parse(data) }
  }

  @Test(arguments: unsafeNames)
  func aPeerRoleThatWouldBreakAHeaderIsRefused(role: String) throws {
    let data = try document(role: "ALPHA", peerRole: role)
    #expect(throws: SettingsError.self) { try AgentSettings.parse(data) }
  }
}
