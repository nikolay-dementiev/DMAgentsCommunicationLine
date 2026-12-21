import CommunicationLineInstall
import CommunicationLineSetup
import CommunicationLineWire
import CryptoKit
import Foundation
import Testing

private func agentText(_ name: String, _ extra: String = "") -> String {
  #"{"name":""# + name + #"","client":"claude-code","folder":"/tmp/p""# + extra + "}"
}

private func answersText(
  channel: String = "commline", agents: String = agentText("writer") + "," + agentText("reader"),
  rest: String = ""
) -> String {
  #"{"version":1,"channel":""# + channel + #"","groups":[{"name":"demo","agents":["# + agents
    + "]}]" + rest + "}"
}

private func makePlan(
  _ fixture: SetupFixture, _ text: String, existing: ExistingAccess = ExistingAccess(),
  macOS: Int = 26, walkLimit: Int = 10_000
) throws -> SetupPlan {
  let data = Data(text.utf8)
  let answers = try SetupAnswers.parse(data)
  let report = SetupDiscovery(
    home: fixture.home, userID: 501, launchd: fixture.launchd,
    system: OperatingSystemVersion(majorVersion: macOS, minorVersion: 0, patchVersion: 0),
    walkLimit: walkLimit
  ).run(
    DiscoveryRequest(
      projects: walkLimit == 10_000 ? [] : [fixture.root],
      mailboxes: answers.mailboxes.map { URL(fileURLWithPath: $0.path) }))
  return try SetupPlanner(home: fixture.home, discovery: report)
    .plan(answers, data: data, existing: existing, planPath: "/tmp/plan.json")
}

private func master(_ fixture: SetupFixture, _ agents: String) throws {
  try fixture.write(
    #"{"version":1,"families":{},"agents":{"# + agents + "}}",
    to: fixture.home.appendingPathComponent(".config/agent-mail/agents_settings.json"))
}

private func codes(_ work: () throws -> SetupPlan) -> [CheckFailure.Code] {
  do {
    _ = try work()
    return []
  } catch let refused as PlanRefused {
    return refused.failures.map(\.code)
  } catch {
    return []
  }
}

struct SetupPlanCheckTests {
  @Test func test_anOldSystem_isRefused() throws {
    let fixture = try SetupFixture()

    #expect(
      codes { try makePlan(fixture, answersText(), macOS: 25) } == [.platformUnsupported],
      "nothing runs there")
  }

  @Test func test_everyFailedCheck_isListedAtOnce() throws {
    let fixture = try SetupFixture()
    try master(fixture, #""writer":{"family":"demo","mode":"file"}"#)
    let mailbox = fixture.root.appendingPathComponent("plain.md")
    try fixture.write("no header", to: mailbox)
    let linked = fixture.root.appendingPathComponent("CLAUDE.md")
    try FileManager.default.createSymbolicLink(
      atPath: linked.path, withDestinationPath: mailbox.path)
    let rest =
      #","mailboxes":[{"path":""# + mailbox.path
      + #"","group":"demo","use":"register","roles":{}}]"#
    let agents =
      agentText("writer") + "," + agentText("b", #","instruction_file":""# + linked.path + "\"")

    let found = codes { try makePlan(fixture, answersText(agents: agents, rest: rest)) }

    #expect(
      Set(found) == [.agentExists, .mailboxUnsupported, .instructionFileLinked],
      "\(found)")
  }

  @Test func test_aMailboxOfAnotherGroup_isRefused() throws {
    let fixture = try SetupFixture()
    let mailbox = fixture.root.appendingPathComponent("mailbox.md")
    try fixture.write("## 2026-01-01 00:00 [A -> B: T] s\n", to: mailbox)
    try master(
      fixture,
      #""x":{"family":"elsewhere","mode":"file","file":{"mailbox":""# + mailbox.path + #""}}"#)
    let rest =
      #","mailboxes":[{"path":""# + mailbox.path
      + #"","group":"demo","use":"register","roles":{}}]"#

    #expect(
      codes { try makePlan(fixture, answersText(rest: rest)) } == [.mailboxOfAnotherGroup],
      "it would join two groups in one file")
  }

  @Test func test_whatDiscoveryCouldNotRead_stopsThePlan() throws {
    let fixture = try SetupFixture()
    try fixture.write("x", to: fixture.root.appendingPathComponent("a"))
    try fixture.write("x", to: fixture.root.appendingPathComponent("b"))
    #expect(
      codes { try makePlan(fixture, answersText(), walkLimit: 1) } == [.discoveryTruncated],
      "not found is not the same as not there")
    try fixture.write(
      "no json",
      to: fixture.home.appendingPathComponent(".config/agent-mail/agents_settings.json"))
    #expect(codes { try makePlan(fixture, answersText()) } == [.masterUnreadable], "broken master")
    fixture.launchd.failure = .launchdNotRun("no")
    #expect(
      codes { try makePlan(fixture, answersText()) }.contains(.commlineUnreadable),
      "commline state unknown")
  }

  @Test func test_aFileAgentWithNowhereToGo_isRefused() throws {
    let fixture = try SetupFixture()

    #expect(
      codes { try makePlan(fixture, answersText(channel: "file")) } == [.mailboxFolderNeeded],
      "no mailbox to create")
  }
}

struct SetupPlanSharedValueTests {
  @Test func test_aRoleOrAStateFolderInUse_isRefused() throws {
    let fixture = try SetupFixture()
    let mailbox = fixture.root.appendingPathComponent("mailbox.md")
    try fixture.write("## 2026-01-01 00:00 [A -> B: T] s\n", to: mailbox)
    let state = fixture.home.appendingPathComponent(".local/state/agent-mail/writer").path
    try master(
      fixture,
      #""x":{"family":"demo","mode":"file","state_dir":""# + state
        + #"","file":{"mailbox":""# + mailbox.path + #"","role":"R"}}"#)
    let rest =
      #","mailboxes":[{"path":""# + mailbox.path
      + #"","group":"demo","use":"register","roles":{"reader":"R"}}]"#

    let found = codes { try makePlan(fixture, answersText(rest: rest)) }

    #expect(Set(found) == [.roleTaken, .stateFolderTaken], "\(found)")
  }

  @Test func test_anAgentJoiningAMailbox_isListedBothWaysWithItsHolder() throws {
    let fixture = try SetupFixture()
    let mailbox = fixture.root.appendingPathComponent("mailbox.md")
    try fixture.write("## 2026-01-01 00:00 [A -> B: T] s\n", to: mailbox)
    try master(
      fixture,
      #""x":{"family":"demo","mode":"file","file":{"mailbox":""# + mailbox.path
        + #"","role":"X"}}"#)
    let rest =
      #","mailboxes":[{"path":""# + mailbox.path
      + #"","group":"demo","use":"register","roles":{}}]"#

    let plan = try makePlan(fixture, answersText(agents: agentText("writer"), rest: rest))

    let pairs = plan.access.filter { !$0.whose.hasPrefix("all mail") }
    #expect(
      Set(pairs.map { "\($0.who)>\($0.whose)" }) == ["writer>x", "x>writer"],
      "the holder and the new agent read each other")
    #expect(
      plan.steps.map(\.program).last == "mail-settings"
        && plan.steps.flatMap(\.arguments).contains(mailbox.path),
      "the agent goes on the mailbox that is there, not on commline")
    #expect(!plan.steps.contains { $0.arguments.first == "agent" }, "no principal for it")
  }
}

struct SetupPlanContentTests {
  @Test func test_aNewSetup_givesOnlyWhatAFamilyHasByItself() throws {
    let plan = try makePlan(try SetupFixture(), answersText())

    #expect(
      plan.access == [
        SetupPlan.Access(
          kind: .sendRule, who: "family demo", whose: "family demo", source: "groups[0]")
      ], "no grant and no shared mailbox; agents of one family write to each other")
    #expect(
      plan.steps.map(\.program) == [
        "commline", "commline", "commline", "mail-settings", "mail-settings", "mail-settings",
      ], "install, two agents, init, two mail entries")
    #expect(plan.steps.first?.arguments.first == "install", "commline first")
    #expect(
      plan.commandsForYou == ["commline setup apply --plan /tmp/plan.json"], "one command")
  }

  @Test func test_askedRights_areListedOneByOne() throws {
    let rest =
      #","reads":[{"reader":"reader","agent":"writer"},{"reader":"writer","group":"demo"}]"#

    let plan = try makePlan(try SetupFixture(), answersText(rest: rest))

    #expect(
      Set(plan.access) == [
        SetupPlan.Access(kind: .grant, who: "reader", whose: "writer", source: "reads[0]"),
        SetupPlan.Access(kind: .grant, who: "writer", whose: "reader", source: "reads[1]"),
        SetupPlan.Access(kind: .grant, who: "writer", whose: "family demo", source: "reads[1]"),
        SetupPlan.Access(
          kind: .sendRule, who: "family demo", whose: "family demo", source: "groups[0]"),
      ], "a group is written out per agent, and nobody reads themselves")
  }

  @Test func test_aSharedMailbox_namesEveryReader() throws {
    let fixture = try SetupFixture()
    let rest = #","mailbox_folder":"/tmp/boxes""#

    let plan = try makePlan(fixture, answersText(channel: "file", rest: rest))

    #expect(
      Set(plan.access.map { "\($0.who)>\($0.whose)" }) == ["reader>writer", "writer>reader"],
      "everyone on one file reads all of it")
    #expect(plan.access.allSatisfy { $0.kind == .mailboxReader }, "not a grant")
    #expect(plan.notes.contains { $0.contains("every process") }, "and says what that means")
  }

  @Test func test_rightsAlreadyHeld_areNamedToo() throws {
    let fixture = try SetupFixture()
    try fixture.installCommline()
    fixture.loadOwnService()
    let existing = ExistingAccess(
      grants: [
        .init(readerKind: "principal", reader: "p1", targetKind: "family", target: "demo"),
        .init(readerKind: "family", reader: "other", targetKind: "family", target: "unrelated"),
      ], rules: [.init(from: "outside", to: "demo")])

    let plan = try makePlan(fixture, answersText(), existing: existing)

    #expect(
      Set(plan.access) == [
        SetupPlan.Access(kind: .grant, who: "p1", whose: "family demo", source: "existing"),
        SetupPlan.Access(
          kind: .sendRule, who: "family outside", whose: "family demo", source: "existing"),
        SetupPlan.Access(
          kind: .sendRule, who: "family demo", whose: "family demo", source: "groups[0]"),
      ], "a new agent of demo would be read and written to")
  }

  @Test func test_theHash_coversTheWholeDocumentAndNothingElseChangesIt() throws {
    let fixture = try SetupFixture()
    let first = try makePlan(fixture, answersText())

    #expect(try makePlan(fixture, answersText()) == first, "same input, same plan")
    #expect(
      try makePlan(fixture, answersText(rest: #","round_trip":true"#)).sha256 != first.sha256,
      "one changed answer changes the hash")
    guard case .object(var fields) = first.jsonValue else {
      Issue.record("the plan is an object")
      return
    }
    #expect(fields.removeValue(forKey: "plan_sha256") == .string(first.sha256), "carried")
    #expect(fields.removeValue(forKey: "commands_for_you") != nil, "it only names the plan file")
    let digest = SHA256.hash(data: try WireCoding.encode(WireValue.object(fields)))
    #expect(digest.map { String(format: "%02x", $0) }.joined() == first.sha256, "over the rest")
  }
}

private func register(_ path: String, group: String = "demo", roles: String = "") -> String {
  #"{"path":""# + path + #"","group":""# + group + #"","use":"register","roles":{"# + roles + "}}"
}

private func boxes(_ entries: String...) -> String {
  #","mailboxes":["# + entries.joined(separator: ",") + "]"
}

private func mailboxFile(_ fixture: SetupFixture, _ name: String = "mailbox.md") throws -> String {
  let file = fixture.root.appendingPathComponent(name)
  try fixture.write("## 2026-01-01 00:00 [A -> B: T] s\n", to: file)
  return file.path
}

struct SetupPlanHiddenRightTests {
  @Test func test_oneFileNamedTwice_isRefused() throws {
    let fixture = try SetupFixture()
    let path = try mailboxFile(fixture)
    let link = fixture.root.appendingPathComponent("linked.md").path
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: path)
    for second in [path, path.replacingOccurrences(of: "mailbox.md", with: "MailBox.md")] {
      let rest = boxes(
        register(path, roles: #""writer":"W""#), register(second, roles: #""reader":"R""#))

      let found = codes { try makePlan(fixture, answersText(rest: rest)) }

      #expect(found.contains(.mailboxNamedTwice), "\(second): \(found)")
    }
  }

  @Test func test_aHolderNamedInAnotherSpelling_isStillSeen() throws {
    let fixture = try SetupFixture()
    let path = try mailboxFile(fixture)
    let spelled = path.replacingOccurrences(of: "mailbox.md", with: "MailBox.md")
    try master(
      fixture,
      #""x":{"family":"demo","mode":"file","file":{"mailbox":""# + spelled + #"","role":"X"}}"#)

    let plan = try makePlan(
      fixture, answersText(agents: agentText("writer"), rest: boxes(register(path))))

    #expect(plan.access.map(\.who).contains("x"), "the holder reads the new agent")
  }

  @Test func test_heldRightsThatCannotBeAsked_stopThePlan() throws {
    let fixture = try SetupFixture()
    try fixture.installCommline()
    try fixture.write("db", to: HostLayout(home: fixture.home).databaseURL)

    #expect(
      codes { try makePlan(fixture, answersText()) } == [.commlineUnreadable],
      "starting the service would bring rights nobody has seen")
  }

  @Test func test_principalsOfTheGroupThatAreThere_areListedAndNotDoubled() throws {
    let fixture = try SetupFixture()
    try fixture.installCommline()
    fixture.loadOwnService()
    let existing = ExistingAccess(members: [.init(family: "demo", name: "old")])

    let plan = try makePlan(fixture, answersText(), existing: existing)

    #expect(
      plan.access == [
        SetupPlan.Access(
          kind: .sendRule, who: "demo/old", whose: "family demo", source: "existing"),
        SetupPlan.Access(
          kind: .sendRule, who: "family demo", whose: "family demo", source: "groups[0]"),
      ], "a family writes to itself")
    #expect(
      codes {
        try makePlan(
          fixture, answersText(),
          existing: ExistingAccess(members: [.init(family: "demo", name: "Writer")]))
      } == [.agentExists], "the name is taken in the store")
  }

  @Test func test_aGroupRead_namesTheGroupItsMembersAndWhatItMeansLater() throws {
    let fixture = try SetupFixture()
    try fixture.installCommline()
    fixture.loadOwnService()
    let rest = #","reads":[{"reader":"reader","group":"demo"}]"#

    let plan = try makePlan(
      fixture, answersText(rest: rest),
      existing: ExistingAccess(members: [.init(family: "demo", name: "old")]))

    let read = plan.access.filter { $0.kind == .grant }.map { "\($0.who)>\($0.whose)" }
    #expect(
      Set(read) == ["reader>family demo", "reader>demo/old", "reader>writer"],
      "a family grant reaches everyone in the family: \(read)")
    #expect(plan.notes.contains { $0.contains("later") }, "and whoever joins it: \(plan.notes)")
  }

  @Test func test_heldGrantsOnMailThatReachesAGroup_areListed() throws {
    let fixture = try SetupFixture()
    try fixture.installCommline()
    fixture.loadOwnService()
    func grant(_ reader: String, _ kind: String, _ target: String, _ family: String? = nil)
      -> ExistingAccess.Grant
    {
      .init(
        readerKind: "principal", reader: reader, targetKind: kind, target: target,
        targetFamily: family)
    }
    let existing = ExistingAccess(
      grants: [
        grant("spy1", "principal", "demo/old", "demo"), grant("spy2", "family", "ops"),
        grant("spy3", "principal", "out/y", "out"), grant("no1", "family", "out"),
        grant("no2", "principal", "far/z", "far"),
      ], rules: [.init(from: "ops", to: "demo"), .init(from: "demo", to: "out")])

    let plan = try makePlan(fixture, answersText(), existing: existing)

    #expect(
      Set(plan.access.filter { $0.kind == .grant }.map(\.who)) == ["spy1", "spy2", "spy3"],
      "who reads mail a new agent sends or receives: \(plan.access)")
  }

  @Test func test_oldMailInAJoinedMailbox_isListedWithItsAddresses() throws {
    let fixture = try SetupFixture()
    let path = try mailboxFile(fixture)

    let plan = try makePlan(
      fixture, answersText(agents: agentText("writer"), rest: boxes(register(path))))

    #expect(
      plan.access.map { "\($0.who)>\($0.whose)" } == ["writer>all mail in \(path) (A, B)"],
      "also of those the mail master does not know: \(plan.access)")
  }

  @Test func test_aHardLinkToAMailbox_doesNotHideItsHolder() throws {
    let fixture = try SetupFixture()
    let path = try mailboxFile(fixture)
    let alias = fixture.root.appendingPathComponent("alias.md").path
    try FileManager.default.linkItem(atPath: path, toPath: alias)
    try master(
      fixture,
      #""x":{"family":"demo","mode":"file","file":{"mailbox":""# + path + #"","role":"X"}}"#)

    let plan = try makePlan(
      fixture, answersText(agents: agentText("writer"), rest: boxes(register(alias))))

    #expect(plan.access.map(\.who).contains("x"), "one file, two names: \(plan.access)")
  }

  @Test func test_cursorsThatWouldCollide_areRefused() throws {
    let fixture = try SetupFixture()
    let rest = #","mailbox_folder":"/tmp/boxes""#
    let agents =
      agentText("a", #","label":"Lead""#) + "]},{\"name\":\"two\",\"agents\":["
      + agentText("b", #","label":"lead""#)

    let found = codes {
      try makePlan(fixture, answersText(channel: "file", agents: agents, rest: rest))
    }

    #expect(found == [.roleTaken], "one folder, one read position per role: \(found)")
  }

  @Test func test_aCommandFileThatIsThere_isRefused() throws {
    let fixture = try SetupFixture()
    try fixture.write(
      "mine", to: fixture.home.appendingPathComponent(".claude/commands/commline-my-agent.md"))

    #expect(
      codes { try makePlan(fixture, answersText(agents: agentText("My_Agent"))) }
        == [.commandFileExists], "under the name that apply writes")
  }

  @Test func test_everyStep_saysWhereItActs() throws {
    let fixture = try SetupFixture()
    let rest =
      #","reads":[{"reader":"reader","agent":"writer"}],"sends_across":[{"from_group":"demo","to_group":"demo"}]"#

    let plan = try makePlan(fixture, answersText(rest: rest))

    for step in plan.steps {
      let option: String =
        if step.program == "mail-settings" {
          "--settings-dir"
        } else if ["grant", "rule"].contains(step.arguments.first) {
          "--store"
        } else {
          "--home"
        }
      #expect(step.arguments.contains(option), "\(step.arguments) has \(option)")
    }
  }

  @Test(arguments: [
    agentText("--dry-run"), agentText("a", #","label":"-x""#), agentText("a", #","label":"UI/UX""#),
  ])
  func test_aValueThatWouldBeReadAsSomethingElse_isRefused(agent: String) {
    #expect(throws: AnswersRefusal.self) {
      try SetupAnswers.parse(Data(answersText(agents: agent).utf8))
    }
  }

  @Test func test_aReadOfAnAgentThatStaysOnAFile_isRefused() throws {
    let rest =
      boxes(register("/tmp/m.md")) + #","reads":[{"reader":"writer","agent":"reader"}]"#

    let refusal = #expect(throws: AnswersRefusal.self) {
      try SetupAnswers.parse(Data(answersText(rest: rest).utf8))
    }

    #expect(refusal?.code == .channelMixed, "it has no principal to grant to")
  }

  @Test func test_anotherEncoding_isRefused() throws {
    let data = try #require(answersText().data(using: .utf16LittleEndian))

    #expect(throws: AnswersRefusal.self, "a repeated key would not be seen") {
      try SetupAnswers.parse(data)
    }
  }
}
