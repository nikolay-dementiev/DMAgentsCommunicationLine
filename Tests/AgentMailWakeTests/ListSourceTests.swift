import AgentMailApplication
import AgentMailDomain
import AgentMailKit
import AgentMailWake
import AgentMailWakeState
import Foundation
import Testing

private final class FakeDirectory: CommlineDirectory, @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [(family: String?, binary: String, store: String, token: String)] = []
  var answers: [String: Result<[PrincipalInfo], KitFailure>] = [:]
  var starts: Result<StartStates, KitFailure> = .success(StartStates(known: false))

  func startStates(channel: AgentSettings.CommlineChannel) async throws -> StartStates {
    try starts.get()
  }

  var calls: [(family: String?, binary: String, store: String, token: String)] {
    lock.withLock { recorded }
  }

  func principals(
    family: String?, channel: AgentSettings.CommlineChannel, observerTokenFile: String
  ) async throws -> [PrincipalInfo] {
    lock.withLock {
      recorded.append((family, channel.binary, channel.store, observerTokenFile))
    }
    return try (answers[channel.store] ?? .success([])).get()
  }
}

private func master(_ families: String, _ agents: String) throws -> MasterFile {
  try MasterFile.parse(
    Data(
      """
      {"version":1,"families":{\(families)},"agents":{\(agents)}}
      """.utf8))
}

private func agent(_ name: String, family: String, store: String, id: String) -> String {
  """
  "\(name)":{"family":"\(family)","mode":"commline","state_dir":"/state/\(name)",
  "commline":{"principal_id":"\(id)","binary":"/bin/commline","store":"\(store)",
  "token_file":"/tokens/\(name)"}}
  """
}

private func info(
  _ id: String, family: String, name: String, enabled: Bool = true, pending: Int = 1,
  reach: String = "none", session: PrincipalInfo.Session? = nil
) -> PrincipalInfo {
  PrincipalInfo(
    id: id, family: family, role: "", name: name, enabled: enabled, pending: pending,
    listeningSinceMs: nil, reach: reach, session: session)
}

struct ListSourceTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  private func twoAgents() throws -> (MasterFile, FakeDirectory) {
    let file = try master(
      #""f":{"observer_token_file":"/obs/f"}"#,
      agent("a", family: "f", store: "/s1", id: "p1") + ","
        + agent("b", family: "f", store: "/s1", id: "p2"))
    let directory = FakeDirectory()
    directory.answers["/s1"] = .success([
      info("p1", family: "f", name: "a"), info("p2", family: "f", name: "b"),
    ])
    return (file, directory)
  }

  @Test(arguments: ["ready", "held", "off", "unknown", "some-later-word"])
  func test_onlyAReadyAgent_isOneAboutToBeWoken(state: String) async throws {
    let (file, directory) = try twoAgents()
    directory.starts = .success(
      StartStates(known: true, agents: ["p1": StartStates.Agent(state: state)]))

    let reading = await ListSource(master: file, directory: directory).read()

    #expect(
      reading.rows.filter(\.starting).map(\.key) == (state == "ready" ? ["p1"] : []),
      "only ready keeps a notice back")
  }

  @Test func test_aCommlineThatCannotSay_changesNothing_andIsNoted() async throws {
    let (file, directory) = try twoAgents()
    directory.starts = .failure(KitFailure(code: "commline_failed", message: "no such command"))

    let reading = await ListSource(master: file, directory: directory).read()

    #expect(reading.rows.count == 2, "the mail is still read")
    #expect(reading.rows.allSatisfy { !$0.starting }, "nobody is about to be woken")
    #expect(reading.problems.isEmpty, "no notification about it")
    #expect(reading.notes.first?.contains("commline_failed") == true, "but it is said")
  }

  @Test func test_oneListingIsAskedForTheWholeStore_withTheObserverTokenOfTheFamily() async throws {
    let file = try master(
      #""f":{"observer_token_file":"/obs/f"}"#, agent("a", family: "f", store: "/s1", id: "p1"))
    let directory = FakeDirectory()
    directory.answers["/s1"] = .success([info("p1", family: "f", name: "a")])

    let reading = await ListSource(master: file, directory: directory).read()

    #expect(directory.calls.count == 1, "one call for the store")
    #expect(directory.calls.first?.family == nil, "the whole store, not a family")
    #expect(directory.calls.first?.token == "/obs/f", "the observer token of the family")
    #expect(reading.rows.map(\.key) == ["p1"], "the principal is a row")
    #expect(reading.problems.isEmpty, "nothing is wrong")
  }

  @Test func test_twoAgentsOfTwoFamiliesOnOneStore_areOneCall() async throws {
    let file = try master(
      #""f":{"observer_token_file":"/obs/f"},"g":{"observer_token_file":"/obs/f"}"#,
      agent("a", family: "f", store: "/s1", id: "p1") + ","
        + agent("b", family: "g", store: "/s1", id: "p2"))
    let directory = FakeDirectory()

    _ = await ListSource(master: file, directory: directory).read()

    #expect(directory.calls.count == 1, "the distinct store is the unit, not the family")
  }

  @Test func test_twoFamiliesWithDifferentTokenFilesOnOneStore_areReported() async throws {
    let file = try master(
      #""f":{"observer_token_file":"/obs/f"},"g":{"observer_token_file":"/obs/g"}"#,
      agent("a", family: "f", store: "/s1", id: "p1") + ","
        + agent("b", family: "g", store: "/s1", id: "p2"))

    let reading = await ListSource(master: file, directory: FakeDirectory()).read()

    #expect(reading.problems.map(\.category) == ["observer_token_conflict"], "named, not silent")
  }

  @Test func test_aStoreWithoutAnObserverToken_isNotSeen_andSaysSo() async throws {
    let file = try master(#""f":{}"#, agent("a", family: "f", store: "/s1", id: "p1"))
    let directory = FakeDirectory()

    let reading = await ListSource(master: file, directory: directory).read()

    #expect(directory.calls.isEmpty, "nothing is asked without a token")
    #expect(reading.rows.isEmpty, "no rows")
    #expect(reading.problems.map(\.category) == ["no_observer_token"], "a plain statement")
  }

  @Test func test_onlyEnabledPrincipalsOfFamiliesOfTheMasterAreRows() async throws {
    let file = try master(
      #""f":{"observer_token_file":"/obs/f"},"old":{"observer_token_file":"/obs/f","retired":true}"#,
      agent("a", family: "f", store: "/s1", id: "p1"))
    let directory = FakeDirectory()
    directory.answers["/s1"] = .success([
      info("p1", family: "f", name: "a"),
      info("p2", family: "f", name: "off", enabled: false),
      info("p3", family: "old", name: "retired"),
      info("p4", family: "stranger", name: "sink"),
    ])

    let reading = await ListSource(master: file, directory: directory).read()

    #expect(
      reading.rows.map(\.key) == ["p1"],
      "disabled principals, families with no agent here and strangers are skipped")
  }

  @Test func test_moreAgentsThanTheCap_areCutAndSaid() async throws {
    let file = try master(
      #""f":{"observer_token_file":"/obs/f"}"#, agent("a", family: "f", store: "/s1", id: "p0"))
    let directory = FakeDirectory()
    directory.answers["/s1"] = .success(
      (0..<(WakeLimits.rows + 3)).map { info("p\($0)", family: "f", name: "n\($0)") })

    let reading = await ListSource(master: file, directory: directory).read()

    #expect(reading.rows.count == WakeLimits.rows, "no more rows than the cap")
    #expect(reading.problems.map(\.category) == ["rows_truncated"], "and the cut is a problem")
  }

  @Test func test_aFailure_isAProblemOfThatStoreAndNotARowOfNobody() async throws {
    let file = try master(
      #""f":{"observer_token_file":"/obs/f"}"#, agent("a", family: "f", store: "/s1", id: "p1"))
    let directory = FakeDirectory()
    directory.answers["/s1"] = .failure(KitFailure(code: "commline_unreachable", message: "x"))

    let reading = await ListSource(master: file, directory: directory).read()

    #expect(reading.rows.isEmpty, "no rows")
    #expect(
      reading.problems.map(\.category) == ["commline_unreachable"], "the code is the category")
    #expect(reading.problems.first?.source == "commline:f", "the source is named by its families")
  }

  @Test func test_reachAndSession_becomeTheDeliveryOfTheRow() async throws {
    let file = try master(
      #""f":{"observer_token_file":"/obs/f"}"#,
      agent("a", family: "f", store: "/s1", id: "p1") + ","
        + agent("b", family: "f", store: "/s1", id: "p2") + ","
        + agent("c", family: "f", store: "/s1", id: "p3"))
    let reported = Int(now.timeIntervalSince1970 * 1000) - 5000
    let directory = FakeDirectory()
    directory.answers["/s1"] = .success([
      info("p1", family: "f", name: "a", reach: "wakes"),
      info(
        "p2", family: "f", name: "b", reach: "turn_end",
        session: .init(client: "codex", state: "open", turn: "busy", reportedAtMs: reported)),
      info(
        "p3", family: "f", name: "c",
        session: .init(client: "codex", state: "ended", turn: "idle", reportedAtMs: reported)),
    ])

    let rows = await ListSource(master: file, directory: directory).read().rows
      .sorted { $0.key < $1.key }

    #expect(rows[0].delivery == .wakes, "a parked waiter")
    #expect(
      rows[1].delivery
        == .turnEnd(reportedAt: Date(timeIntervalSince1970: Double(reported) / 1000)),
      "a hooked turn, with when it last reported")
    #expect(rows[2].delivery == .nothing, "an ended session reaches nothing")
    #expect(rows[1].client == "codex" && rows[1].sessionOpen, "the open session of b")
    #expect(rows[2].sessionOpen == false, "the ended session of c")
    #expect(
      rows[1].busySince == Date(timeIntervalSince1970: Double(reported) / 1000),
      "an open busy turn says since when")
    #expect(rows[0].busySince == nil && rows[2].busySince == nil, "no turn, no time")
    #expect(rows[0].source == "commline", "the source of the count")
  }

  @Test func test_aRetiredFamily_livesOnCommlineAndIsWatched() async throws {
    let file = try master(
      #""f":{"observer_token_file":"/obs/f"},"old":{"observer_token_file":"/obs/f","retired":true}"#,
      agent("a", family: "f", store: "/s1", id: "p1") + ","
        + agent("z", family: "old", store: "/s2", id: "p9"))
    let directory = FakeDirectory()
    directory.answers["/s1"] = .success([info("p1", family: "f", name: "a")])
    directory.answers["/s2"] = .success([info("p9", family: "old", name: "z")])

    let reading = await ListSource(master: file, directory: directory).read()

    #expect(
      directory.calls.map(\.store).sorted() == ["/s1", "/s2"],
      "the store of a retired family is asked: it has nothing but commline")
    #expect(reading.rows.map(\.key).sorted() == ["p1", "p9"], "its principal is a row")
  }
}
