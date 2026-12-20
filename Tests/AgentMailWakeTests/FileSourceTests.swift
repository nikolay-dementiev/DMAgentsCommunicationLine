import AgentMailAdapters
import AgentMailApplication
import AgentMailDomain
import AgentMailKit
import AgentMailTestSupport
import AgentMailWake
import AgentMailWakeState
import Foundation
import Testing

private final class CountingPeeker: FilePeeker, @unchecked Sendable {
  private let lock = NSLock()
  private var seen: [String] = []
  var answer: PeekOutcome = .count(1)

  var peeked: [String] { lock.withLock { seen } }

  func unhandled(_ settings: AgentSettings) async -> PeekOutcome {
    lock.withLock { seen.append(settings.agent) }
    return answer
  }
}

private final class FaultingPeeker: FilePeeker, @unchecked Sendable {
  let healthy: String
  init(healthy: String) { self.healthy = healthy }

  func unhandled(_ settings: AgentSettings) async -> PeekOutcome {
    settings.agent == healthy ? .count(1) : .fault("unreadable")
  }
}

private struct World {
  let folder = TemporaryFolder()

  func master(agents: [String] = ["alice"], mode: String = "file", commline: Bool = false) throws
    -> MasterFile
  {
    let entries = agents.map { name -> String in
      let channel =
        commline
        ? #","commline":{"principal_id":"pid-\#(name)","binary":"/b/commline","store":"/s","token_file":"/t/\#(name)"}"#
        : ""
      return """
        "\(name)":{"family":"fam","mode":"\(mode)","state_dir":"\(folder.file("state-\(name)"))",
        "file":{"format":"markdown-headers","arrow":"->","mailbox":"\(folder.file("box-\(name)/MAILBOX.md"))",
        "role":"R\(name.uppercased())","seen":"\(folder.file("box-\(name)/seen"))",
        "lock":"\(folder.file("box-\(name)/lock"))"}\(channel)}
        """
    }
    return try MasterFile.parse(
      Data(
        """
        {"version":1,"families":{"fam":{}},"agents":{\(entries.joined(separator: ","))}}
        """.utf8))
  }

  func mailbox(_ text: String, for name: String = "alice") {
    folder.write("box-\(name)/MAILBOX.md", text)
  }

  func path(_ name: String = "alice") -> String { folder.file("box-\(name)/MAILBOX.md") }
}

struct FileSourceTests {
  @Test func test_anUnchangedMailbox_isNotReadAgain_andAChangedOneIs() async throws {
    let world = World()
    world.mailbox("one")
    let peeker = CountingPeeker()
    let source = FileSource(master: try world.master(), peeker: peeker)

    _ = await source.read()
    _ = await source.read()
    #expect(peeker.peeked == ["alice"], "the second look found the same signature")

    world.mailbox("one and a longer text")
    _ = await source.read()
    #expect(peeker.peeked == ["alice", "alice"], "a changed size is read again")
  }

  @Test func test_aChangedLedger_isReadAgain() async throws {
    let world = World()
    world.mailbox("one")
    let peeker = CountingPeeker()
    let source = FileSource(master: try world.master(), peeker: peeker)
    _ = await source.read()

    world.folder.write("state-alice/ledger.jsonl", "{}\n")
    _ = await source.read()

    #expect(peeker.peeked.count == 2, "handled mail is in the ledger, not in the mailbox")
  }

  @Test func test_aRowCarriesTheCount_theSource_andTheKeyOfAFileOnlyAgent() async throws {
    let world = World()
    world.mailbox("one")
    let peeker = CountingPeeker()
    peeker.answer = .count(3)

    let reading = await FileSource(master: try world.master(), peeker: peeker).read()

    #expect(reading.rows.map(\.key) == ["fam/alice"], "family and name")
    #expect(reading.rows.first?.pending == 3, "the count")
    #expect(reading.rows.first?.source == "file", "the source")
    #expect(reading.rows.first?.delivery == .nothing, "nothing parks a waiter")
  }

  @Test func test_aDualAgent_isKeyedByItsPrincipalId() async throws {
    let world = World()
    world.mailbox("one")

    let reading = await FileSource(
      master: try world.master(mode: "dual", commline: true), peeker: CountingPeeker()
    ).read()

    #expect(reading.rows.map(\.key) == ["pid-alice"], "the same key as its commline rows")
  }

  @Test func test_anAgentInCommlineMode_isNotLookedAtInItsFile() async throws {
    let world = World()
    world.mailbox("one")
    let peeker = CountingPeeker()

    let reading = await FileSource(
      master: try world.master(mode: "commline", commline: true), peeker: peeker
    ).read()

    #expect(peeker.peeked.isEmpty && reading.rows.isEmpty, "only file and dual agents")
  }

  @Test func test_aHeldWaiterLock_meansTheAgentIsListening() async throws {
    let world = World()
    world.mailbox("one")
    world.folder.write("state-alice/waiter.lock", "")
    let lease = try FlockWaiterLock(path: world.folder.file("state-alice/waiter.lock")).acquire()
    defer { lease?.release() }

    let reading = await FileSource(master: try world.master(), peeker: CountingPeeker()).read()

    #expect(lease != nil, "the test holds the lock")
    #expect(reading.rows.first?.delivery == .wakes, "a parked waiter")
  }

  @Test func test_aMissingMailbox_isNoMail_andNoProblem() async throws {
    let world = World()
    let peeker = CountingPeeker()

    let reading = await FileSource(master: try world.master(), peeker: peeker).read()

    #expect(reading.problems.isEmpty, "nothing is wrong with a mailbox that is not there yet")
    #expect(reading.rows.first?.pending == 0, "no mail")
    #expect(peeker.peeked.isEmpty, "nothing to read")
  }

  @Test func test_aMailboxThatIsALink_aPipeOrTooLarge_isAProblem_andIsNotOpened() async throws {
    let world = World()
    let peeker = CountingPeeker()
    try FileManager.default.createDirectory(
      atPath: world.folder.file("box-alice"), withIntermediateDirectories: true)
    world.mailbox("elsewhere")
    try FileManager.default.createSymbolicLink(
      atPath: world.folder.file("link"), withDestinationPath: world.path())
    try FileManager.default.removeItem(atPath: world.path())
    try FileManager.default.createSymbolicLink(
      atPath: world.path(), withDestinationPath: world.folder.file("link"))

    let linked = await FileSource(master: try world.master(), peeker: peeker).read()
    #expect(linked.problems.map(\.category) == ["mailbox_unfit"], "a link is refused")

    try FileManager.default.removeItem(atPath: world.path())
    #expect(mkfifo(world.path(), 0o600) == 0, "a pipe is made")
    let piped = await FileSource(master: try world.master(), peeker: peeker).read()
    #expect(
      piped.problems.map(\.category) == ["mailbox_unfit"], "a pipe is refused, not waited for")

    try FileManager.default.removeItem(atPath: world.path())
    world.mailbox(String(repeating: "x", count: 8 * 1_048_576 + 1))
    let large = await FileSource(master: try world.master(), peeker: peeker).read()
    #expect(large.problems.map(\.category) == ["mailbox_unfit"], "over the limit")
    #expect(peeker.peeked.isEmpty, "no unfit file was opened")
  }

  @Test func test_aPeekThatFails_isAProblemOfThatAgent_withNoTextOfTheFile() async throws {
    let world = World()
    world.mailbox("one")
    let peeker = CountingPeeker()
    peeker.answer = .fault("torn line: ## secret subject")

    let reading = await FileSource(master: try world.master(), peeker: peeker).read()

    #expect(reading.problems.map(\.category) == ["mailbox_unreadable"], "a fixed category")
    #expect(
      reading.problems.allSatisfy { !$0.detail.contains("secret") }, "no excerpt of the mailbox")
  }

  @Test func test_moreChangedMailboxesThanThePeekLimit_areReadOnTheNextTicks() async throws {
    let world = World()
    let names = (0..<(WakeLimits.peeksPerTick + 5)).map { "a\($0)" }
    for name in names { world.mailbox("one", for: name) }
    let peeker = CountingPeeker()
    let source = FileSource(master: try world.master(agents: names), peeker: peeker)

    _ = await source.read()
    #expect(peeker.peeked.count == WakeLimits.peeksPerTick, "no more than the limit in a tick")
    _ = await source.read()
    #expect(peeker.peeked.count == names.count, "the rest on the next tick, each once")
  }

  @Test func test_mailboxesThatKeepFailing_doNotStarveAHealthyOneBehindThem() async throws {
    let world = World()
    let names = (0...WakeLimits.peeksPerTick).map { String(format: "b%02d", $0) }
    for name in names { world.mailbox("one", for: name) }
    let healthy = try #require(names.last, "the last name sorts last")
    let peeker = FaultingPeeker(healthy: healthy)
    let source = FileSource(master: try world.master(agents: names), peeker: peeker)

    var found: [SourceRow] = []
    for _ in 0..<3 { found = await source.read().rows.filter { $0.name == healthy } }

    #expect(
      found.map(\.pending) == [1],
      "the healthy mailbox behind \(WakeLimits.peeksPerTick) failing ones is counted within three ticks"
    )
  }

  @Test func test_severalBudgetsOfFailingMailboxes_areAllLookedAtWithinFourTicks() async throws {
    let world = World()
    let names = (0..<(3 * WakeLimits.peeksPerTick + 1)).map { String(format: "c%03d", $0) }
    for name in names { world.mailbox("one", for: name) }
    let peeker = CountingPeeker()
    peeker.answer = .fault("unreadable")
    let source = FileSource(master: try world.master(agents: names), peeker: peeker)

    for _ in 0..<4 { _ = await source.read() }

    #expect(
      Set(peeker.peeked) == Set(names),
      "every mailbox is looked at within four ticks, whatever its place in the order")
  }

  @Test func test_aMailboxPastThePeekBudgetWithNoCountYet_isAProblemAndNotZeroMail() async throws {
    let world = World()
    let names = (0..<(WakeLimits.peeksPerTick + 3)).map { "a\($0)" }
    for name in names { world.mailbox("one", for: name) }
    let source = FileSource(master: try world.master(agents: names), peeker: CountingPeeker())

    let reading = await source.read()

    #expect(reading.rows.count == WakeLimits.peeksPerTick, "only the counted agents have a row")
    #expect(
      reading.problems.map(\.category) == Array(repeating: "mailbox_deferred", count: 3),
      "the others say that they were not counted")
  }

  @Test func test_aWaiterLockThatCannotBeRead_isAProblemOfThatAgentAndNotASilentNobody()
    async throws
  {
    let world = World()
    world.mailbox("one")
    world.folder.write("state-alice/waiter.lock", "")
    let lock = world.folder.file("state-alice/waiter.lock")
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: lock)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lock) }

    let reading = await FileSource(master: try world.master(), peeker: CountingPeeker()).read()

    #expect(reading.rows.isEmpty, "no row says that nobody listens")
    #expect(reading.problems.map(\.category) == ["waiter_lock_unreadable"], "the reason is named")
  }
}
