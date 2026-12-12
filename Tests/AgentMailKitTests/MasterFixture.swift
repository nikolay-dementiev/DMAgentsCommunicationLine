import AgentMailKit
import Foundation

/// A valid master document for the synthetic family `fam` with agents `alice` (ALPHA, file) and
/// `bob` (BETA, dual). Tests change it through `mutate` to produce one fault at a time.
enum MasterFixture {
  static func object(root: String = "/r") -> [String: Any] {
    func file(_ role: String) -> [String: Any] {
      [
        "format": "markdown-headers", "arrow": "->", "mailbox": "\(root)/box/MAILBOX.md",
        "role": role, "seen": "\(root)/box/\(role).seen", "lock": "\(root)/box/append.lock",
      ]
    }
    func commline(_ id: String) -> [String: Any] {
      [
        "binary": "/bin/commline", "store": "\(root)/store", "principal_id": id,
        "token_file": "\(root)/tokens/\(id).token",
      ]
    }
    return [
      "version": 1,
      "families": [
        "fam": ["observer_token_file": "\(root)/observer.token", "quiet_window_s": 600]
      ],
      "agents": [
        "alice": [
          "family": "fam", "mode": "file", "state_dir": "\(root)/state/alice",
          "file": file("ALPHA"), "commline": commline("pid-alice"),
        ],
        "bob": [
          "family": "fam", "mode": "dual", "state_dir": "\(root)/state/bob",
          "file": file("BETA"), "commline": commline("pid-bob"),
          "facade": ["reference_ms": 1000, "verified_ms": 2000],
        ],
      ],
    ]
  }

  static func data(root: String = "/r", mutate: (inout [String: Any]) -> Void = { _ in }) -> Data {
    var value = object(root: root)
    mutate(&value)
    return (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])) ?? Data()
  }

  static func edit(
    _ value: inout [String: Any], agent: String, _ change: (inout [String: Any]) -> Void
  ) {
    var agents = value["agents"] as? [String: Any] ?? [:]
    var entry = agents[agent] as? [String: Any] ?? [:]
    change(&entry)
    agents[agent] = entry
    value["agents"] = agents
  }
}
