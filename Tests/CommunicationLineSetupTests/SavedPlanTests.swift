import CommunicationLineSetup
import CommunicationLineWire
import Foundation
import Testing

private let answersText =
  #"{"version":1,"channel":"file","mailbox_folder":"/tmp/boxes","groups":[{"name":"demo","agents":["#
  + #"{"name":"writer","client":"claude-code","folder":"/tmp/p"},"#
  + #"{"name":"reader","client":"claude-code","folder":"/tmp/p"}]}]}"#

private func made(in fixture: SetupFixture) throws -> SetupPlan {
  let data = Data(answersText.utf8)
  let report = SetupDiscovery(
    home: fixture.home, userID: 501, launchd: fixture.launchd,
    system: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0),
    walkLimit: 10_000
  ).run(DiscoveryRequest(projects: [], mailboxes: []))
  return try SetupPlanner(home: fixture.home, discovery: report)
    .plan(
      SetupAnswers.parse(data), data: data, existing: ExistingAccess(), planPath: "/tmp/plan.json")
}

private func file(_ plan: SetupPlan, edit: (inout [String: WireValue]) -> Void = { _ in }) throws
  -> Data
{
  guard case .object(var document) = plan.jsonValue else { return Data() }
  edit(&document)
  return try WireCoding.encode(WireValue.object(document))
}

struct SavedPlanTests {
  @Test func test_aPlanThatWasNotTouched_hasNoDifference() throws {
    let fixture = try SetupFixture()
    let plan = try made(in: fixture)

    let saved = try SavedPlan(try file(plan))

    #expect(saved.answers == Data(answersText.utf8), "from these it is made again")
    #expect(saved.differences(from: plan) == [], "the file says what would run")
  }

  @Test(arguments: ["steps", "access", "notes", "discover"])
  func test_anEditedPart_isNamed(part: String) throws {
    let fixture = try SetupFixture()
    let plan = try made(in: fixture)

    let saved = try SavedPlan(try file(plan) { $0[part] = .array([]) })

    #expect(saved.differences(from: plan) == [part], "also with plan_sha256 left as it was")
  }

  @Test func test_anAddedField_andAnotherCommandLine() throws {
    let fixture = try SetupFixture()
    let plan = try made(in: fixture)

    let added = try SavedPlan(try file(plan) { $0["extra"] = .string("x") })
    let moved = try SavedPlan(try file(plan) { $0["commands_for_you"] = .array([]) })

    #expect(added.differences(from: plan) == ["extra"], "nothing unknown is let through")
    #expect(moved.differences(from: plan) == [], "it only names the plan file")
  }

  @Test(arguments: [
    "not json", #"[1]"#, #"{"version":2,"answers":"{}","plan_sha256":"a"}"#,
    #"{"version":1,"plan_sha256":"a"}"#,
  ])
  func test_aFileThatIsNoPlan_isRefused(text: String) {
    #expect(throws: PlanInvalid.self) { try SavedPlan(Data(text.utf8)) }
  }
}
