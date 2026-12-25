import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStore
import Foundation
import Testing

/// Where a letter comes from: the service writes it while sending, from the open start of the
/// sender, and a letter that reaches an agent with an open start joins that start.
struct LetterOriginTests {
  private let fixture: MessagingFixture

  init() throws {
    fixture = try MessagingFixture()
    fixture.processes.run(100, startedAt: 5000)
  }

  private var database: RawDatabase { get throws { try fixture.identity.raw() } }

  /// An open start of `agent`, whose client is the running process unless `pid` says otherwise.
  private func open(
    _ id: Int, for agent: Principal, depth: Int = 0, pid: Int = 100, roots: [Int] = []
  ) throws {
    try database.execute(
      """
      INSERT INTO starts (id, agent, kind, session_id, client_pid, client_pid_start_ms,
        reserved_at_ms, warmth, reserved_cents, depth)
      VALUES (\(id), '\(agent.id.rawValue)', 'wake', 's', \(pid), 5000, 1, 'warm', 50, \(depth))
      """)
    for root in roots {
      try database.execute("INSERT INTO start_roots VALUES (\(id), \(root), 1, 0)")
    }
  }

  private func origin(of letter: MessageID) throws -> String {
    try database.text(
      """
      SELECT depth || ' ' || coalesce(origin_start, 'own') FROM messages
      WHERE id = '\(letter.rawValue)'
      """)
  }

  private func start(_ id: Int) throws -> String {
    try database.text(
      """
      SELECT depth || ' ' || coalesce(outcome, 'open') || ' roots:' || coalesce((SELECT group_concat(root || '/' || charged, ',' ORDER BY root)
          FROM start_roots WHERE start_id = \(id)), '')
      FROM starts WHERE id = \(id)
      """)
  }

  @Test func test_aLetterOfAnAgentWithoutAStart_isItsOwnRoot() throws {
    let letter = try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer)

    #expect(try origin(of: letter) == "0 own", "depth 0 and no origin")
  }

  @Test func test_aLetterWrittenInAStart_namesItAndIsOneDeeper() throws {
    try open(7, for: fixture.alpha, depth: 2)

    let letter = try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer)

    #expect(try origin(of: letter) == "3 7", "one deeper than the start it was written in")
  }

  private func allow(_ agent: Principal, by source: StartSource) throws {
    _ = try SQLiteStartRuleStore(store: fixture.identity.store).add(
      agent: agent.id, source: source, kind: .wake, at: fixture.clock.now())
  }

  @Test func test_aCoveredLetterToAnAgentWithAStart_bringsItsOwnRoot() throws {
    try allow(fixture.alphaPeer, by: .principal(fixture.alpha.id))
    try open(8, for: fixture.alphaPeer, roots: [1000])

    try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer)

    #expect(try start(8) == "0 open roots:1/0,1000/1", "its root is carried and not charged")
  }

  @Test func test_aCoveredJoiningLetter_bringsEveryRootOfItsStartAndTheGreatestDepth() throws {
    try allow(fixture.alphaPeer, by: .family(fixture.alpha.family))
    try open(7, for: fixture.alpha, depth: 2, roots: [500, 600])
    try open(8, for: fixture.alphaPeer, depth: 1, roots: [600])

    try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer)

    #expect(try start(8) == "3 open roots:500/0,600/1", "the charged root stays charged")

    try fixture.mail(from: fixture.alphaHeadToken, to: fixture.alphaPeer)

    #expect(try start(8).hasPrefix("3 open"), "a shallower letter lowers nothing")
  }

  @Test func test_anUncoveredJoiningLetter_bringsNeitherDepthNorRoots() throws {
    try open(7, for: fixture.alpha, depth: 2, roots: [500])
    try open(8, for: fixture.alphaPeer, depth: 1, roots: [600])

    try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer)

    #expect(try start(8) == "1 open roots:600/1", "no rule names its sender")
  }

  @Test func test_aLetterToItself_bringsNothing_evenUnderARuleOfItsFamily() throws {
    try allow(fixture.alpha, by: .family(fixture.alpha.family))
    try open(7, for: fixture.alpha, depth: 2, roots: [500])

    try fixture.mail(from: fixture.alphaToken, to: fixture.alpha)

    #expect(try start(7) == "2 open roots:500/1", "an agent does not deepen its own start")
  }

  @Test func test_aStartWhoseProcessIsGone_endsWhenItsAgentSends() throws {
    try open(7, for: fixture.alpha, depth: 2, pid: 101)

    let letter = try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer)

    #expect(try origin(of: letter) == "0 own", "a dead start is no origin")
    #expect(try start(7).hasPrefix("2 process_gone"), "and it is ended")
  }

  @Test func test_aStartWhoseProcessIsGone_takesNoLetter() throws {
    try open(8, for: fixture.alphaPeer, pid: 101)

    try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer)

    #expect(try start(8) == "0 process_gone roots:", "ended when a letter reaches it")
  }

  @Test func test_theReadOfASend_findsOpenStartsByIndex() throws {
    let plan = try database.plan(of: SQLiteMessageStore.openStartsSQL(agents: 3))

    #expect(plan.contains("starts_one_open"), "by the index of open starts: \(plan)")
    #expect(!plan.contains("SCAN"), "no walk over the starts: \(plan)")
  }

  @Test func test_anEndedStart_isNeitherOriginNorJoined() throws {
    try open(7, for: fixture.alpha)
    try database.execute("UPDATE starts SET ended_at_ms = 2, outcome = 'turn_ended'")

    let letter = try fixture.mail(from: fixture.alphaToken, to: fixture.alphaPeer)

    #expect(try origin(of: letter) == "0 own", "an ended start is past")
    #expect(try start(7) == "0 turn_ended roots:", "and takes nothing")
  }
}
