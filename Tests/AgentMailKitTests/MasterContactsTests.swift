import AgentMailDomain
import AgentMailKit
import Foundation
import Testing

/// The fixture master plus a second family `other` with the agent `ann`, whose name sorts before
/// `bob` while its family sorts after `fam`: the order of the address book cannot pass by name alone.
enum ContactsFixture {
  static func foreign(_ name: String, from agents: [String: Any]) -> [String: Any] {
    var copy = agents["alice"] as? [String: Any] ?? [:]
    copy["family"] = "other"
    copy["state_dir"] = "/r/state/\(name)"
    var commline = copy["commline"] as? [String: Any] ?? [:]
    commline["principal_id"] = "pid-\(name)"
    commline["token_file"] = "/r/tokens/pid-\(name).token"
    copy["commline"] = commline
    var file = copy["file"] as? [String: Any] ?? [:]
    file["role"] = "R\(name.uppercased())"
    file["seen"] = "/r/box/\(name).seen"
    copy["file"] = file
    return copy
  }

  static func object(
    contacts: Any? = nil, _ mutate: (inout [String: Any]) -> Void = { _ in }
  ) -> [String: Any] {
    var value = MasterFixture.object()
    var families = value["families"] as? [String: Any] ?? [:]
    families["other"] = ["quiet_window_s": 600]
    value["families"] = families
    var agents = value["agents"] as? [String: Any] ?? [:]
    agents["ann"] = foreign("ann", from: agents)
    value["agents"] = agents
    if let contacts { MasterFixture.edit(&value, agent: "alice") { $0["contacts"] = contacts } }
    mutate(&value)
    return value
  }

  static func data(
    contacts: Any? = nil, _ mutate: (inout [String: Any]) -> Void = { _ in }
  ) -> Data {
    let value = object(contacts: contacts, mutate)
    return (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])) ?? Data()
  }

  /// `count` agents of the family `other`, named `x0`, `x1`, ..., and alice's contacts naming them all.
  static func crowd(_ count: Int) -> @Sendable (inout [String: Any]) -> Void {
    { value in
      var agents = value["agents"] as? [String: Any] ?? [:]
      let names = (0..<count).map { "x\($0)" }
      for name in names { agents[name] = foreign(name, from: agents) }
      value["agents"] = agents
      MasterFixture.edit(&value, agent: "alice") { $0["contacts"] = names }
    }
  }
}

@Suite struct MasterContactsTests {
  @Test func contactsJoinTheFamilyPeersSortedByFamilyThenName() throws {
    let master = try MasterFile.parse(ContactsFixture.data(contacts: ["ann"]))
    let peers = master.peers(of: "alice")
    #expect(
      peers.map(\.name) == ["bob", "ann"], "family peers first, then the contact of family other")
    #expect(peers.map(\.family) == ["fam", "other"], "every peer carries its family")
    #expect(peers.last?.role == nil, "the role of another family's mailbox is never printed")
    #expect(peers.last?.principalID == "pid-ann", "the contact is reached by its principal id")
    #expect(
      peers.last?.mode == .commline,
      "a peer of another family shares no mailbox file, so it is reached through commline only")
  }

  @Test func withoutContactsThePeersAreTheFamilyAndCarryTheirFamily() throws {
    let master = try MasterFile.parse(ContactsFixture.data())
    #expect(master.peers(of: "alice").map(\.name) == ["bob"], "only the family")
    #expect(
      master.peers(of: "alice").first?.family == "fam", "the family is printed for a peer of it")
    #expect(master.agents["alice"]?.contacts == [], "no contacts by default")
  }

  @Test func aContactIsOneWay() throws {
    let master = try MasterFile.parse(ContactsFixture.data(contacts: ["ann"]))
    #expect(master.peers(of: "ann").map(\.name) == [], "ann does not get alice for free")
    #expect(
      master.peers(of: "bob").map(\.name) == ["alice"],
      "a contact of alice is not a peer of bob, her family mate")
  }

  private static let faults: [(String, @Sendable (inout [String: Any]) -> Void)] = [
    (
      "a contact that is not in the file",
      { MasterFixture.edit(&$0, agent: "alice") { $0["contacts"] = ["ghost"] } }
    ),
    (
      "the agent as its own contact",
      { MasterFixture.edit(&$0, agent: "alice") { $0["contacts"] = ["alice"] } }
    ),
    (
      "a contact of its own family",
      { MasterFixture.edit(&$0, agent: "alice") { $0["contacts"] = ["bob"] } }
    ),
    (
      "a contact listed twice",
      { MasterFixture.edit(&$0, agent: "alice") { $0["contacts"] = ["ann", "ann"] } }
    ),
    (
      "contacts that are not a list",
      { MasterFixture.edit(&$0, agent: "alice") { $0["contacts"] = "ann" } }
    ),
    (
      "a contact that is not text",
      { MasterFixture.edit(&$0, agent: "alice") { $0["contacts"] = [1] } }
    ),
    (
      "a contact without a commline channel",
      {
        MasterFixture.edit(&$0, agent: "ann") { $0["commline"] = nil }
        MasterFixture.edit(&$0, agent: "alice") { $0["contacts"] = ["ann"] }
      }
    ),
    (
      "an agent without a commline channel that lists contacts",
      {
        MasterFixture.edit(&$0, agent: "alice") {
          $0["commline"] = nil
          $0["contacts"] = ["ann"]
        }
      }
    ),
    ("more than 64 contacts", ContactsFixture.crowd(65)),
    (
      "an agent name with a slash",
      {
        var agents = $0["agents"] as? [String: Any] ?? [:]
        agents["a/b"] = ContactsFixture.foreign("ab", from: agents)
        $0["agents"] = agents
      }
    ),
  ]

  @Test(arguments: faults.map(\.0))
  func eachFaultRejectsTheWholeDocument(name: String) throws {
    let fault = try #require(Self.faults.first { $0.0 == name }, "the fault exists")
    #expect(throws: MasterError.self, "\(name) is rejected") {
      _ = try MasterFile.parse(ContactsFixture.data(fault.1))
    }
  }

  @Test func sixtyFourContactsAreAccepted() throws {
    let master = try MasterFile.parse(ContactsFixture.data(ContactsFixture.crowd(64)))
    #expect(master.peers(of: "alice").count == 65, "the family peer and 64 contacts")
  }

  @Test func addingAContactWritesItAndTheResultParses() throws {
    let master = try MasterFile.parse(ContactsFixture.data())
    let edited = try master.addingContact("ann", to: "alice")
    #expect(
      try MasterFile.parse(edited).agents["alice"]?.contacts == ["ann"],
      "the contact is in the file")
  }

  @Test func addingARefusedContactChangesNothing() throws {
    let master = try MasterFile.parse(ContactsFixture.data(contacts: ["ann"]))
    #expect(
      throws: MasterError.invalid("ann is already a contact of alice"),
      "a second add of the same contact"
    ) {
      _ = try master.addingContact("ann", to: "alice")
    }
    #expect(throws: MasterError.self, "a contact of the own family") {
      _ = try master.addingContact("bob", to: "alice")
    }
    #expect(throws: MasterError.self, "the agent itself") {
      _ = try master.addingContact("alice", to: "alice")
    }
    #expect(throws: MasterError.self, "a name that is not in the file") {
      _ = try master.addingContact("ghost", to: "alice")
    }
    #expect(throws: MasterError.self, "an agent that is not in the file") {
      _ = try master.addingContact("ann", to: "ghost")
    }
  }

  @Test func removingAContactTakesItOut() throws {
    let master = try MasterFile.parse(ContactsFixture.data(contacts: ["ann"]))
    let edited = try master.removingContact("ann", from: "alice")
    #expect(try MasterFile.parse(edited).agents["alice"]?.contacts == [], "no contact is left")
    #expect(throws: MasterError.self, "a contact that is not there cannot be removed") {
      _ = try master.removingContact("ghost", from: "alice")
    }
  }
}
