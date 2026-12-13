import AgentMailAdapters
import AgentMailDomain
import AgentMailApplication
import AgentMailHook
import AgentMailTestSupport
import Foundation
import Testing

private func waiting(_ counted: MailCounter.Outcome) throws -> MailCounter.Waiting {
  guard case .waiting(let value) = counted else { throw Skipped("\(counted)") }
  return value
}

private struct Skipped: Error {
  let reason: String
  init(_ reason: String) { self.reason = reason }
}

private func isSkipped(_ counted: MailCounter.Outcome) -> Bool {
  if case .skipped = counted { return true }
  return false
}

struct MailCounterTests {
  private let world: MailWorld

  init() throws { world = try MailWorld() }

  @Test func test_count_ofAnEmptyMailbox_hasNothing() async throws {
    let value = try waiting(await world.counter().count(world.binding))

    #expect(value.keys.isEmpty, "\(value.keys)")
    #expect(value.stateDir == world.stateDir, "from the settings")
    #expect(value.settingsDir == world.settingsDir, "the folder the hook read")
  }

  @Test func test_count_hasOneKeyPerMessage_withoutItsText() async throws {
    try world.deliver("SENTINEL-subject", body: "SENTINEL-body")
    try world.deliver("second")

    let value = try waiting(await world.counter().count(world.binding))

    #expect(Set(value.keys).count == 2, "\(value.keys)")
    #expect(!value.keys.joined().contains("SENTINEL"), "no mail text in a key")
  }

  @Test func test_count_changesNothingInTheMailbox() async throws {
    try world.deliver("one")
    let before = world.folder.read("box/MAILBOX.md")

    _ = await world.counter().count(world.binding)

    #expect(world.folder.read("box/MAILBOX.md") == before, "mailbox")
    #expect(!world.folder.exists("box/ALPHA.seen"), "no cursor")
  }

  /// A handled message whose copy still waits is the next `inbox` call's work, not the hook's.
  @Test func test_count_doesNotFinishTheAcknowledgingOfHandledMail() async throws {
    try world.deliver("one")
    let first = try waiting(await world.counter().count(world.binding))
    let ledger = JSONLLedger(
      path: "\(world.stateDir)/ledger.jsonl", lockPath: "\(world.stateDir)/ledger.lock")
    let shown = try #require(first.keys.first)
    let key = try #require(ItemKey(parsing: shown))
    try ledger.markHandled(key)

    let value = try waiting(await world.counter().count(world.binding))

    #expect(value.keys.isEmpty, "handled")
    #expect(!world.folder.exists("box/ALPHA.seen"), "no cursor moved")
  }

  /// Reading everything again is right for `inbox`, and a forced turn on a doubt here.
  @Test(arguments: ["not a number", "999999"])
  func test_count_withADoubtfulCursor_countsNothingFromTheMailbox(cursor: String) async throws {
    try world.deliver("one")
    world.folder.write("box/ALPHA.seen", "\(cursor)\n")

    let value = try waiting(await world.counter().count(world.binding))

    #expect(value.keys.isEmpty, "\(value.keys)")
    #expect(value.degraded.joined().contains("cursor"), "and it says why: \(value.degraded)")
  }

  @Test func test_count_whenTheScriptFails_skipsEvenWithACache() async throws {
    try world.deliver("one")
    _ = await world.counter().count(world.binding)
    try world.script("exit 1")

    #expect(isSkipped(await world.counter().count(world.binding)), "a cache is not enough")
  }

  /// A torn record stays for good, and `inbox` counts with the lines that can be read.
  @Test func test_count_withALineThatCannotBeRead_countsAndSaysHowMany() async throws {
    try world.deliver("one")
    try FileManager.default.createDirectory(
      atPath: world.stateDir, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    world.folder.write("state/ledger.jsonl", "not json\n{\"v\":1,\"ke")

    let value = try waiting(await world.counter().count(world.binding))

    #expect(value.keys.count == 1, "as `inbox` would show: \(value.keys)")
    #expect(value.unreadableLines == 2, "\(value.unreadableLines)")
  }

  @Test func test_count_whenTheLedgerCannotBeReadAtAll_skips() async throws {
    try world.deliver("one")
    try FileManager.default.createDirectory(
      atPath: world.stateDir, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    world.folder.write("state/ledger.jsonl", "")
    try FileManager.default.setAttributes(
      [.posixPermissions: 0], ofItemAtPath: "\(world.stateDir)/ledger.jsonl")

    #expect(isSkipped(await world.counter().count(world.binding)), "handled or not is unknown")
  }

  @Test(arguments: ["box/MAILBOX.md", "state/ledger.jsonl"])
  func test_count_overASizeLimit_skips(file: String) async throws {
    try FileManager.default.createDirectory(
      atPath: world.stateDir, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let limit = file.hasPrefix("box") ? HookLimits.mailboxBytes : HookLimits.ledgerBytes
    world.folder.write(file, String(repeating: "\n", count: limit + 1))

    #expect(isSkipped(await world.counter().count(world.binding)), "\(file)")
  }

  @Test func test_count_withAPipeAsTheEventLog_skipsWithoutOpeningIt() async throws {
    try FileManager.default.createDirectory(
      atPath: world.stateDir, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    #expect(mkfifo("\(world.stateDir)/events.jsonl", 0o600) == 0, "a pipe")

    #expect(isSkipped(await world.counter().count(world.binding)), "no wait on a pipe")
  }

  @Test func test_count_ofAnAgentWithoutASettingsScript_skips() async throws {
    let binding = WakeBinding(
      client: .codex, folder: world.project,
      agent: .facade(name: "nobody", settingsDir: nil, stateDir: nil))

    #expect(isSkipped(await world.counter().count(binding)), "unknown agent")
  }
}

/// An agent that only has a commline channel, counted through a real service.
struct CommlineCountTests {
  private let folder = TemporaryFolder()

  private func binding(
    _ service: CommlineTestService, _ agent: CommlineTestService.Agent
  ) -> WakeBinding {
    WakeBinding(
      client: .codex, folder: folder.path,
      agent: .commline(
        name: agent.name, binary: service.commlineBinary, store: service.store,
        tokenFile: agent.tokenFile, stateDir: folder.file("state")))
  }

  @Test func test_count_readsTheInboxOfTheToken() async throws {
    let service = try await CommlineTestService.start()
    let alice = try await service.addAgent(family: "fam", name: "alice")
    let bob = try await service.addAgent(family: "fam", name: "bob")
    let runner = ProcessGroupRunner(groups: ProcessGroups())
    let sent = try await runner.run(
      ProcessSpec(
        executable: service.commlineBinary,
        arguments: [
          "--store", service.store, "--token-file", bob.tokenFile, "send", "--to",
          alice.principalID, "--subject", "s", "--body", "b",
        ]), timeout: .seconds(hangGuard))
    #expect(sent.status == 0, "\(String(decoding: sent.stderr, as: UTF8.self))")
    let counter = MailCounter(home: folder.path, runner: runner) { _ in }

    let value = try waiting(await counter.count(binding(service, alice)))
    let none = try waiting(await counter.count(binding(service, bob)))

    #expect(value.keys.count == 1 && none.keys.isEmpty, "\(value.keys) \(none.keys)")
    #expect(value.settingsDir == nil, "no settings script")
    await service.stop()
  }
}

/// A `dual` message of a sender the agent does not list: one message, so one count.
struct MailCounterStrangerTests {
  @Test func test_count_ofADualMessageFromAStranger_isOne() async throws {
    let world = try MailWorld()
    let service = try await CommlineTestService.start()
    let reader = try await service.addAgent(family: "fam", name: "alice")
    let stranger = try await service.addAgent(family: "fam", name: "carol")
    let id = "33333333-0000-4000-8000-000000000000"
    try world.addCommline(service, as: reader)
    world.folder.write(
      "box/MAILBOX.md",
      "## 2026-10-17 09:05 [CAROL -> ALPHA: T] s\nMail-Id: \(id) route=dual "
        + "sender=\(stranger.principalID)\n\nbody\n")
    let body = world.folder.write("body", "body\n")
    let sent = try await service.run(
      [
        "send", "--to", reader.principalID, "--subject", "[T] s", "--body-file", body,
        "--mail-id", id,
      ], as: stranger)
    try #require(sent.status == 0, "send: \(sent.stderr)")

    let value = try waiting(await world.counter().count(world.binding))

    #expect(value.keys.count == 1, "one message on two channels: \(value.keys)")
    await service.stop()
  }
}
