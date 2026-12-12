import AgentMailDomain
import AgentMailKit
import Foundation
import Testing

@Suite struct MasterFileTests {
  @Test func aValidDocumentParsesIntoTheModel() throws {
    let master = try MasterFile.parse(MasterFixture.data())
    #expect(master.agents.keys.sorted() == ["alice", "bob"], "both agents are read")
    let bob = try #require(master.agents["bob"], "bob exists")
    #expect(bob.mode == .dual, "mode")
    #expect(bob.family == "fam", "family")
    #expect(bob.stateDir == "/r/state/bob", "state folder")
    #expect(bob.file?.role == "BETA", "file role")
    #expect(bob.commline?.principalID == "pid-bob", "principal")
    #expect(bob.facade == MasterFile.Facade(referenceMs: 1000, verifiedMs: 2000), "facade marker")
    #expect(master.families["fam"]?.quietWindowSeconds == 600, "quiet window")
    #expect(master.families["fam"]?.retired == false, "not retired by default")
  }

  @Test func theQuietWindowDefaultsTo600Seconds() throws {
    let data = MasterFixture.data { $0["families"] = ["fam": [String: Any]()] }
    #expect(
      try MasterFile.parse(data).families["fam"]?.quietWindowSeconds == 600, "the default window")
  }

  private static let faults: [(String, @Sendable (inout [String: Any]) -> Void)] = [
    ("version 2", { $0["version"] = 2 }),
    ("no version", { $0["version"] = nil }),
    ("unknown mode", { MasterFixture.edit(&$0, agent: "bob") { $0["mode"] = "turbo" } }),
    ("mode of the wrong type", { MasterFixture.edit(&$0, agent: "bob") { $0["mode"] = 3 } }),
    (
      "relative mailbox",
      {
        MasterFixture.edit(&$0, agent: "bob") {
          var file = $0["file"] as? [String: Any] ?? [:]
          file["mailbox"] = "box/MAILBOX.md"
          $0["file"] = file
        }
      }
    ),
    (
      "relative token file",
      {
        MasterFixture.edit(&$0, agent: "bob") {
          var channel = $0["commline"] as? [String: Any] ?? [:]
          channel["token_file"] = "tokens/x"
          $0["commline"] = channel
        }
      }
    ),
    ("relative state folder", { MasterFixture.edit(&$0, agent: "bob") { $0["state_dir"] = "s" } }),
    (
      "state folder of the wrong type",
      {
        MasterFixture.edit(&$0, agent: "bob") { $0["state_dir"] = 5 }
      }
    ),
    ("unknown family", { MasterFixture.edit(&$0, agent: "bob") { $0["family"] = "ghost" } }),
    (
      "dual without a commline channel",
      { MasterFixture.edit(&$0, agent: "bob") { $0["commline"] = nil } }
    ),
    (
      "commline mode without a commline channel",
      {
        MasterFixture.edit(&$0, agent: "bob") {
          $0["mode"] = "commline"
          $0["commline"] = nil
        }
      }
    ),
    (
      "file mode without a file channel",
      { MasterFixture.edit(&$0, agent: "alice") { $0["file"] = nil } }
    ),
    (
      "two agents with one role",
      {
        MasterFixture.edit(&$0, agent: "bob") {
          var file = $0["file"] as? [String: Any] ?? [:]
          file["role"] = "ALPHA"
          $0["file"] = file
        }
      }
    ),
    (
      "two agents with one principal",
      {
        MasterFixture.edit(&$0, agent: "bob") {
          var channel = $0["commline"] as? [String: Any] ?? [:]
          channel["principal_id"] = "pid-alice"
          $0["commline"] = channel
        }
      }
    ),
    (
      "agent name with a slash",
      {
        var agents = $0["agents"] as? [String: Any] ?? [:]
        agents["../x"] = agents["bob"]
        $0["agents"] = agents
      }
    ),
    (
      "agent name with a quote",
      {
        var agents = $0["agents"] as? [String: Any] ?? [:]
        agents["o'neil"] = agents["bob"]
        $0["agents"] = agents
      }
    ),
    (
      "file format the facade does not read",
      {
        MasterFixture.edit(&$0, agent: "bob") {
          var file = $0["file"] as? [String: Any] ?? [:]
          file["format"] = "yaml"
          $0["file"] = file
        }
      }
    ),
    (
      "agent name starting with a dot",
      {
        var agents = $0["agents"] as? [String: Any] ?? [:]
        agents[".hidden"] = agents["bob"]
        $0["agents"] = agents
      }
    ),
    (
      "verified marker without a reference time",
      {
        MasterFixture.edit(&$0, agent: "bob") {
          $0["facade"] = ["verified_ms": 2000]
        }
      }
    ),
    (
      "verified before the reference",
      {
        MasterFixture.edit(&$0, agent: "bob") {
          $0["facade"] = ["reference_ms": 5000, "verified_ms": 2000]
        }
      }
    ),
    (
      "retired family that still has a file channel",
      {
        $0["families"] = ["fam": ["retired": true, "observer_token_file": "/o"]]
      }
    ),
    (
      "negative quiet window",
      { $0["families"] = ["fam": ["quiet_window_s": -1, "observer_token_file": "/o"]] }
    ),
    (
      "a quiet window large enough to overflow a millisecond count",
      { $0["families"] = ["fam": ["quiet_window_s": Int.max, "observer_token_file": "/o"]] }
    ),
    ("agents of the wrong type", { $0["agents"] = ["bob": "nope"] }),
  ]

  @Test(arguments: faults.map(\.0))
  func eachFaultRejectsTheWholeDocument(name: String) throws {
    let fault = try #require(Self.faults.first { $0.0 == name }, "the fault exists")
    #expect(throws: MasterError.self, "\(name) is rejected") {
      _ = try MasterFile.parse(MasterFixture.data(mutate: fault.1))
    }
  }

  @Test func notJSONAtAllIsRejected() {
    #expect(throws: MasterError.self, "text is not a document") {
      _ = try MasterFile.parse(Data("hello".utf8))
    }
    #expect(throws: MasterError.self, "an array is not a document") {
      _ = try MasterFile.parse(Data("[]".utf8))
    }
  }

  @Test func theAddressBookOfAnAgentHoldsOnlyItsPeersAndNoPaths() throws {
    let master = try MasterFile.parse(MasterFixture.data())
    let peers = master.peers(of: "alice")
    #expect(peers.map(\.name) == ["bob"], "the other agent of the family")
    #expect(peers.first?.role == "BETA", "its file role")
    #expect(peers.first?.principalID == "pid-bob", "its principal")
    #expect(peers.first?.mode == .dual, "its mode")
  }

  @Test func anEditKeepsFieldsThisVersionDoesNotKnow() throws {
    var object = MasterFixture.object()
    object["note"] = "hand written"
    MasterFixture.edit(&object, agent: "alice") { $0["comment"] = ["keep": true] }
    let data = try JSONSerialization.data(withJSONObject: object)
    let edited = try MasterFile.parse(data).settingMode(.dual, for: "alice")
    let text = String(decoding: edited, as: UTF8.self)
    #expect(text.contains("hand written"), "a top-level note survives")
    #expect(text.contains("comment"), "an agent-level field survives")
    #expect(try MasterFile.parse(edited).agents["alice"]?.mode == .dual, "the mode changed")
  }

  @Test func anEditThatBreaksTheDocumentIsRefused() throws {
    let master = try MasterFile.parse(MasterFixture.data())
    #expect(throws: MasterError.self, "an unknown agent cannot be edited") {
      _ = try master.settingMode(.file, for: "ghost")
    }
    let withoutCommline = try MasterFile.parse(
      MasterFixture.data { MasterFixture.edit(&$0, agent: "alice") { $0["commline"] = nil } })
    #expect(throws: MasterError.self, "dual needs a commline channel") {
      _ = try withoutCommline.settingMode(.dual, for: "alice")
    }
  }
  @Test(arguments: ["A:B", "A[1", "A]1", "A\nB", "A -> B"])
  func aRoleThatWouldBreakAHeaderIsRefused(role: String) {
    let data = MasterFixture.data { value in
      MasterFixture.edit(&value, agent: "bob") { agent in
        var file = agent["file"] as? [String: Any] ?? [:]
        file["role"] = role
        agent["file"] = file
      }
    }
    #expect(throws: MasterError.self) { try MasterFile.parse(data) }
  }

}
