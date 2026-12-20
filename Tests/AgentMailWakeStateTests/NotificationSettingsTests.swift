import AgentMailWakeState
import Foundation
import Testing

struct NotificationSettingsTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)
  private func parse(_ json: String) throws -> NotificationSettings {
    let object = try JSONSerialization.jsonObject(
      with: Data(json.utf8), options: .fragmentsAllowed)
    return try NotificationSettings.parse(object)
  }

  @Test func test_noObject_isTheDefault() throws {
    let settings = try NotificationSettings.parse(nil)

    #expect(settings == NotificationSettings(), "nothing paused")
    #expect(settings.detail == .names, "names by default")
  }

  @Test func test_pauseOfAll_ofAFamily_andOfAnAgent_eachWorkOnTheirOwn() throws {
    let until = Int(now.timeIntervalSince1970 * 1000) + 60_000
    let settings = try parse(
      #"{"paused":{"all":null,"families":{"f":\#(until)},"agents":{"p1":"forever"}}}"#)

    #expect(settings.isPaused(key: "x", family: "other", now: now) == false, "nothing else")
    #expect(settings.isPaused(key: "x", family: "f", now: now), "the family")
    #expect(settings.isPaused(key: "p1", family: "other", now: now), "the agent, forever")
    #expect(
      settings.isPaused(key: "x", family: "f", now: now.addingTimeInterval(61)) == false,
      "the family pause ended")
    #expect(
      settings.isPaused(key: "p1", family: "other", now: now.addingTimeInterval(1e9)),
      "forever does not end")
  }

  @Test func test_pauseOfAll_coversEveryone() throws {
    let settings = try parse(#"{"paused":{"all":"forever"}}"#)

    #expect(settings.isPaused(key: "any", family: "any", now: now), "all means all")
  }

  @Test func test_anEndedPauseOfAll_pausesNobody() throws {
    var settings = NotificationSettings()
    settings.pausedAll = .until(now.addingTimeInterval(-1))

    #expect(settings.isPaused(key: "k", family: "f", now: now) == false, "it ended a second ago")
  }

  @Test func test_anAgentPause_matchesTheWholeKeyAndNotItsLastPart() throws {
    var settings = NotificationSettings()
    settings.pausedAgents["fam/alice"] = .forever

    #expect(settings.isPaused(key: "fam/alice", family: "fam", now: now), "the whole key")
    #expect(settings.isPaused(key: "other/alice", family: "other", now: now) == false, "same name")
    #expect(settings.isPaused(key: "alice", family: "fam", now: now) == false, "a bare name")
  }

  @Test func test_detail_isRead_andAnUnknownOneIsRefused() throws {
    #expect(try parse(#"{"detail":"minimal"}"#).detail == .minimal, "minimal")
    #expect(throws: NotificationSettings.Fault.self, "an unknown detail is not guessed") {
      _ = try parse(#"{"detail":"everything"}"#)
    }
  }

  @Test(arguments: [
    #"[]"#, #"{"paused":[]}"#, #"{"paused":{"all":"never"}}"#, #"{"paused":{"all":1.5}}"#,
    #"{"paused":{"all":-3}}"#, #"{"paused":{"families":{"f":true}}}"#,
    #"{"paused":{"agents":{"":"forever"}}}"#, #"{"unknown":1}"#,
  ])
  func test_aBrokenObject_isRefused(json: String) {
    #expect(throws: NotificationSettings.Fault.self, "refused: \(json)") { _ = try parse(json) }
  }

  @Test func test_tooManyEntries_areRefused() throws {
    let agents = (0...WakeLimits.pauseEntries).map { "\"a\($0)\":\"forever\"" }.joined(
      separator: ",")

    #expect(throws: NotificationSettings.Fault.self, "an unbounded file is not read") {
      _ = try parse(#"{"paused":{"agents":{\#(agents)}}}"#)
    }
  }

  @Test func test_encoding_parsesBackToTheSame_andDropsEndedPauses() throws {
    var settings = NotificationSettings()
    settings.pausedAll = .until(now.addingTimeInterval(600))
    settings.pausedFamilies["f"] = .forever
    settings.pausedFamilies["gone"] = .until(now.addingTimeInterval(-1))
    settings.pausedAgents["fam/alice"] = .until(now.addingTimeInterval(60))
    settings.detail = .minimal

    let object = settings.pruned(now: now).jsonObject()
    let back = try NotificationSettings.parse(object)

    #expect(back.pausedFamilies.keys.sorted() == ["f"], "the ended pause is not written")
    #expect(back.pausedAll == settings.pausedAll, "all, with its end")
    #expect(back.pausedAgents == settings.pausedAgents, "the agent, with its end")
    #expect(back.detail == .minimal, "the detail")
  }
}
