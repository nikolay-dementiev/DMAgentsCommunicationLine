import AgentMailTestSupport
import Foundation
import Testing

/// The facade reaches the agents of its settings document: the family and, since the address book
/// can hold contacts, agents of another family. The service rule below it stays family-wide.
@Suite(.serialized, .timeLimit(.minutes(10))) struct CrossFamilySendTests {
  private func plantPeers(_ world: World, _ extra: [[String: Any]]) throws {
    let path = world.folder.file("docs/alice.json")
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    var document = try #require(
      try JSONSerialization.jsonObject(with: data) as? [String: Any], "the settings document")
    let family = document["family"] as? String ?? ""
    var peers = (document["peers"] as? [[String: Any]] ?? []).map { peer -> [String: Any] in
      var copy = peer
      copy["family"] = family
      return copy
    }
    peers.append(contentsOf: extra)
    // The order the view script prints: by family, then by name.
    peers.sort {
      ("\($0["family"] ?? "")", "\($0["name"] ?? "")") < (
        "\($1["family"] ?? "")", "\($1["name"] ?? "")"
      )
    }
    document["peers"] = peers
    try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
      .write(to: URL(fileURLWithPath: path))
  }

  /// `role` plants what a hand-written document could say: the role of the contact's own family file.
  private func contact(
    _ agent: CommlineTestService.Agent, name: String? = nil, role: String? = nil,
    family: String = "other"
  ) -> [String: Any] {
    var peer: [String: Any] = [
      "name": name ?? agent.name, "family": family, "principal_id": agent.principalID,
      "mode": "commline",
    ]
    if let role { peer["role"] = role }
    return peer
  }

  private func mailbox(_ world: World) throws -> String {
    try String(contentsOfFile: world.folder.file("box/MAILBOX.md"), encoding: .utf8)
  }

  private func send(_ world: World, to name: String, subject: String) async throws -> Outcome {
    try await world.run(
      [
        "--as", "alice", "--json", "send", "--to", name, "--tag", "T", "--subject", subject,
        "--body-file", "-",
      ], stdin: "body\n")
  }

  @Test func aContactOfAnotherFamilyGetsTheMailWhenAnOwnerRuleAllowsIt() async throws {
    let world = try await World()
    let carol = try await world.service.addAgent(family: "other", name: "carol")
    try plantPeers(world, [contact(carol)])
    let rule = try await world.service.run(["rule", "add", "fam", "other"])
    #expect(rule.status == 0, "the owner lets family fam write to family other: \(rule.stderr)")

    let sent = try await send(world, to: "carol", subject: "crossing")

    #expect(sent.status == 0, "delivered through commline: \(sent.stdout) \(sent.stderr)")
    let inbox = try await world.service.run(["inbox"], as: carol)
    #expect(inbox.stdout.contains("crossing"), "carol holds the mail: \(inbox.stdout)")
  }

  @Test func withoutAnOwnerRuleTheServiceStillRefusesAnotherFamily() async throws {
    let world = try await World()
    let carol = try await world.service.addAgent(family: "other", name: "carol")
    try plantPeers(world, [contact(carol)])

    let sent = try await send(world, to: "carol", subject: "refused")

    #expect(sent.status != 0, "the family-wide rule below the address book still holds")
    let inbox = try await world.service.run(["inbox"], as: carol)
    #expect(!inbox.stdout.contains("refused"), "nothing reached carol: \(inbox.stdout)")
  }

  @Test func aNameThatTwoFamiliesShareIsAUsageErrorThatListsBothWaysToWriteIt() async throws {
    let world = try await World()
    let other = try await world.service.addAgent(family: "other", name: "bob2")
    try plantPeers(world, [contact(other, name: "bob")])

    let sent = try await send(world, to: "bob", subject: "which")

    #expect(sent.status == 2, "a usage error: \(sent.stdout) \(sent.stderr)")
    let error = try #require(
      try sent.errorDocument()["error"] as? [String: Any], "an error document")
    let message = error["message"] as? String ?? ""
    #expect(
      message.contains("fam/bob") && message.contains("other/bob"),
      "both qualified names are listed: \(message)")
  }

  @Test func aQualifiedNameReachesThePeerOfThatFamily() async throws {
    let world = try await World()
    let other = try await world.service.addAgent(family: "other", name: "bob2")
    try plantPeers(world, [contact(other, name: "bob")])
    _ = try await world.service.run(["rule", "add", "fam", "other"])

    let sent = try await send(world, to: "other/bob", subject: "qualified")

    #expect(sent.status == 0, "delivered: \(sent.stdout) \(sent.stderr)")
    let inbox = try await world.service.run(["inbox"], as: other)
    #expect(inbox.stdout.contains("qualified"), "the peer of family other holds it")
    let family = try await world.service.run(["inbox"], as: world.bob)
    #expect(!family.stdout.contains("qualified"), "and the bob of family fam does not")
  }

  @Test func anAgentThatIsNotInTheAddressBookIsStillRefused() async throws {
    let world = try await World()
    _ = try await world.service.addAgent(family: "other", name: "carol")

    let sent = try await send(world, to: "carol", subject: "nobody")

    #expect(sent.status == 2, "unknown recipient is a usage error: \(sent.stderr)")
  }

  @Test func aMailTheServiceRefusesStaysOutOfTheOwnMailboxEvenWhenARoleMatches() async throws {
    let world = try await World()
    let carol = try await world.service.addAgent(family: "other", name: "carol")
    try plantPeers(world, [contact(carol, role: "BETA")])

    let sent = try await send(world, to: "carol", subject: "crossrefused")

    #expect(sent.status != 0, "a refused mail is not a success")
    #expect(!(try mailbox(world)).contains("crossrefused"), "nothing in the mailbox of the family")
    let bob = try await world.run(["--as", "bob", "--json", "inbox"])
    #expect(!bob.stdout.contains("crossrefused"), "bob, who has the same role, sees nothing")
  }

  @Test func aResendAfterARefusalStaysOutOfTheOwnMailbox() async throws {
    let world = try await World()
    let carol = try await world.service.addAgent(family: "other", name: "carol")
    try plantPeers(world, [contact(carol, role: "BETA")])
    let sent = try await send(world, to: "carol", subject: "crossresend")
    let mailID = try #require(try sent.json()["mail_id"] as? String, "the Mail-Id")

    let again = try await world.run(["--as", "alice", "--json", "resend", mailID])

    #expect(again.status != 0, "still refused")
    #expect(!(try mailbox(world)).contains("crossresend"), "nothing in the mailbox of the family")
  }

  @Test func aBrokenSettingsScriptDoesNotSendACrossFamilyMailToTheFile() async throws {
    let world = try await World()
    let carol = try await world.service.addAgent(family: "other", name: "carol")
    try plantPeers(world, [contact(carol, role: "BETA")])
    _ = try await world.service.run(["rule", "add", "fam", "other"])
    _ = try await world.run(["--as", "alice", "--json", "inbox"])
    let script = "\(world.home)/.config/agent-mail/agents_settings_alice.sh"
    try "#!/bin/bash\nexit 1\n".write(toFile: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)

    _ = try await send(world, to: "carol", subject: "crossoverride")

    #expect(
      !(try mailbox(world)).contains("crossoverride"), "the cached settings keep it off the file")
  }

  @Test(arguments: ["file", "dual"])
  func aContactWithTheRoleOfAFamilyMateDoesNotRenameTheMate(mode: String) async throws {
    let world = try await World(aliceMode: mode)
    let aaron = try await world.service.addAgent(family: "aaa", name: "aaron")
    try plantPeers(world, [contact(aaron, role: "BETA", family: "aaa")])
    _ = try await world.run(
      [
        "--as", "bob", "--json", "send", "--to", "alice", "--tag", "T", "--subject", "frombob",
        "--body-file", "-",
      ], stdin: "b\n")

    let inbox = try await world.run(["--as", "alice", "--json", "inbox"])

    #expect(!inbox.stdout.contains("aaron"), "the mail is from bob: \(inbox.stdout)")
    #expect(
      inbox.stdout.components(separatedBy: "\"frombob\"").count == 2,
      "one mail, its copies merged: \(inbox.stdout)")
  }

  @Test func aContactIsNotWrittenToOnSettingsThatTheScriptDidNotJustPrint() async throws {
    let world = try await World()
    let carol = try await world.service.addAgent(family: "other", name: "carol")
    try plantPeers(world, [contact(carol)])
    _ = try await world.service.run(["rule", "add", "fam", "other"])
    _ = try await world.run(["--as", "alice", "--json", "inbox"])
    let script = "\(world.home)/.config/agent-mail/agents_settings_alice.sh"
    try "#!/bin/bash\nexit 1\n".write(toFile: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)

    let sent = try await send(world, to: "carol", subject: "oncache")

    #expect(sent.status != 0, "a contact the cache still lists may have been removed since")
    #expect(sent.stderr.contains("stale_settings"), "the refusal names itself: \(sent.stderr)")
    let inbox = try await world.service.run(["inbox"], as: carol)
    #expect(!inbox.stdout.contains("oncache"), "nothing reached carol: \(inbox.stdout)")
  }

  @Test func aResendToAContactOnCachedSettingsIsRefusedToo() async throws {
    let world = try await World()
    let carol = try await world.service.addAgent(family: "other", name: "carol")
    try plantPeers(world, [contact(carol)])
    let first = try await send(world, to: "carol", subject: "resendcache")
    let mailID = try #require(try first.json()["mail_id"] as? String, "the Mail-Id")
    _ = try await world.service.run(["rule", "add", "fam", "other"])
    let script = "\(world.home)/.config/agent-mail/agents_settings_alice.sh"
    try "#!/bin/bash\nexit 1\n".write(toFile: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)

    let again = try await world.run(["--as", "alice", "--json", "resend", mailID])

    #expect(again.status != 0, "the cached contact list is not trusted for a resend")
    let inbox = try await world.service.run(["inbox"], as: carol)
    #expect(!inbox.stdout.contains("resendcache"), "nothing reached carol: \(inbox.stdout)")
  }
}
