import CommunicationLineInstall
import Foundation
import Testing

/// The plan file of `family migrate` names one family and its agents. Every rule is refused with
/// the file and the field in the message, before anything is created.
struct FamilyPlanTests {
  private static let file = "/plans/example.json"

  private func parse(_ json: String) throws -> FamilyPlan {
    try FamilyPlan.parse(Data(json.utf8), file: Self.file)
  }

  /// The refusal of `json`, or a recorded issue when it was accepted.
  private func refusal(of json: String) -> FamilyPlanError? {
    do {
      _ = try parse(json)
      Issue.record("the plan was accepted: \(json)")
      return nil
    } catch let error as FamilyPlanError {
      return error
    } catch {
      Issue.record("not a plan error: \(error)")
      return nil
    }
  }

  private func expectRefused(
    _ json: String, field: String, sourceLocation: SourceLocation = #_sourceLocation
  ) {
    guard let error = refusal(of: json) else { return }
    #expect(error.file == Self.file, "names the file", sourceLocation: sourceLocation)
    #expect(
      error.field == field, "names the field \(field), not \(error.field)",
      sourceLocation: sourceLocation)
    #expect(
      "\(error)".contains(Self.file), "the text names the file", sourceLocation: sourceLocation)
    #expect(
      "\(error)".contains(field), "the text names the field", sourceLocation: sourceLocation)
  }

  private func plan(agents: String, family: String = "\"example\"") -> String {
    "{\"family\": \(family), \"agents\": [\(agents)]}"
  }

  private let head =
    "{\"role\": \"head\", \"name\": \"example-head\", \"reads_family\": true}"
  private let builder = "{\"role\": \"agent\", \"name\": \"example-builder\"}"

  @Test func test_aPlanWithAHeadAndAgents_isRead_inFileOrder_withTheirClients() throws {
    let parsed = try parse(
      plan(
        agents: """
          {"role": "head", "name": "example-head", "client": "claude-code", "reads_family": true},
          {"role": "agent", "name": "example-builder", "client": "claude-code"},
          {"role": "agent", "name": "example-reviewer"}
          """))

    #expect(parsed.family == "example", "the family")
    #expect(
      parsed.agents.map(\.name) == ["example-head", "example-builder", "example-reviewer"],
      "the agents in file order")
    #expect(parsed.agents.map(\.role) == ["head", "agent", "agent"], "their roles")
    #expect(
      parsed.agents.map(\.client) == [.claudeCode, .claudeCode, nil],
      "a client only where the plan gives one")
  }

  @Test func test_aPlanFile_isReadFromItsPath_andAMissingOneIsRefusedByName() throws {
    let folder = URL(fileURLWithPath: "/tmp/plan-" + UUID().uuidString.prefix(8).lowercased())
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("plan.json")
    try plan(agents: "\(head), \(builder)").write(to: file, atomically: true, encoding: .utf8)

    #expect(try FamilyPlan.load(from: file.path).family == "example", "a plan file is read")
    do {
      _ = try FamilyPlan.load(from: folder.appendingPathComponent("missing.json").path)
      Issue.record("a missing file was accepted")
    } catch let error as FamilyPlanError {
      #expect(error.file.hasSuffix("missing.json"), "the refusal names the file")
      #expect(error.field == "(plan)", "and the plan as a whole")
    }
  }

  @Test func test_aPlanThatIsNotJSON_saysWhereTheParserStopped() {
    let error = refusal(of: "{\"family\": \"example\", \"agents\": [")

    #expect(
      error?.reason.hasPrefix("is not valid JSON: ") == true
        && (error?.reason.count ?? 0) > "is not valid JSON: ".count + 10,
      "the parser's reason follows: \(String(describing: error?.reason))")
  }

  @Test func test_aPlanThatIsNotAJSONObject_isRefused() {
    expectRefused("[1, 2]", field: "(plan)")
    expectRefused("not json", field: "(plan)")
  }

  @Test func test_theFamily_followsTheRulesOfAgentAdd() {
    expectRefused(plan(agents: "\(head), \(builder)", family: "\"\""), field: "family")
    expectRefused(plan(agents: "\(head), \(builder)", family: "\"a`b\""), field: "family")
    expectRefused(plan(agents: "\(head), \(builder)", family: "\"a\\nb\""), field: "family")
    expectRefused(plan(agents: "\(head), \(builder)", family: "\"a@b\""), field: "family")
    expectRefused(plan(agents: "\(head), \(builder)", family: "\"a$b\""), field: "family")
    expectRefused("{\"agents\": [\(head), \(builder)]}", field: "family")
  }

  @Test func test_everyName_followsTheRulesOfAgentAdd() {
    let bad = ["", "a`b", "a\\u0007b", "   ", "a@b", "$1"]
    for name in bad {
      let agent = "{\"role\": \"agent\", \"name\": \"\(name)\"}"
      expectRefused(plan(agents: "\(head), \(agent)"), field: "agents[1].name")
    }
  }

  @Test func test_aFamilyOrNameWithSpacesAtAnEnd_isRefused_becauseTheServiceStoresItTrimmed() {
    // The service trims both before it stores a principal, so "x " would be compared with the
    // enabled principal "x" as a different name and then created as a second "x".
    for padded in [" example", "example ", "\\u00a0example"] {
      expectRefused(plan(agents: "\(head), \(builder)", family: "\"\(padded)\""), field: "family")
    }
    for padded in [" example-builder", "example-builder ", "example-builder\\u00a0"] {
      let agent = "{\"role\": \"agent\", \"name\": \"\(padded)\"}"
      expectRefused(plan(agents: "\(head), \(agent)"), field: "agents[1].name")
    }
    expectRefused(
      plan(agents: "{\"role\": \"head\", \"name\": \" example-head\"}, \(builder)"),
      field: "agents[0].name")
  }

  @Test func test_anyRoleOrNone_andOneAgentIsEnough() throws {
    let parsed = try parse(
      plan(
        agents: """
          {"name": "plain"}, {"role": "reviewer", "name": "second"},
          {"role": "head", "name": "third", "reads_family": false},
          {"role": "head", "name": "fourth", "reads_family": true}
          """))

    #expect(parsed.agents.map(\.role) == [nil, "reviewer", "head", "head"], "any label or none")
    #expect(
      parsed.agents.map(\.readsFamily) == [false, false, false, true],
      "a family grant only where the plan asks for it")
    #expect(try parse(plan(agents: "{\"name\": \"only\"}")).agents.count == 1, "one agent")
  }

  @Test func test_aRefusedCharacter_isNamedWithItsField() {
    let error = refusal(of: plan(agents: "{\"name\": \"a@b\"}"))

    #expect(error?.field == "agents[0].name", "the field")
    #expect(error?.reason.hasSuffix("(found @)") == true, "the character: \(error?.reason ?? "")")
  }

  @Test func test_aPlanWithoutAgents_isRefused() {
    expectRefused(plan(agents: ""), field: "agents")
  }

  @Test func test_aRoleIsANonEmptyText_withoutSpacesAtAnEnd() {
    for role in ["\"\"", "\" lead\"", "\"a`b\"", "3", "null", "\"a@b\"", "\"$1\""] {
      expectRefused(plan(agents: "{\"role\": \(role), \"name\": \"x\"}"), field: "agents[0].role")
    }
  }

  @Test func test_readsFamily_isABoolean() {
    for value in ["1", "0", "\"yes\"", "null"] {
      expectRefused(
        plan(agents: "{\"name\": \"x\", \"reads_family\": \(value)}"),
        field: "agents[0].reads_family")
    }
  }

  @Test func test_aHeadThatDoesNotSayWhetherItReadsItsFamily_isRefusedWithTheWayToSayIt() {
    let error = refusal(
      of: plan(agents: "{\"name\": \"x\"}, {\"role\": \"head\", \"name\": \"lead\"}"))

    #expect(error?.field == "agents[1].reads_family", "the field to add")
    #expect(
      error?.reason.contains("gives no right") == true
        && error?.reason.contains("\"reads_family\": true") == true,
      "the reason says what changed and what to write: \(error?.reason ?? "")")
  }

  @Test func test_aClientIsOptional_butWhenGivenItIsOneAgentAddAccepts() {
    expectRefused(
      plan(agents: "\(head), {\"role\": \"agent\", \"name\": \"x\", \"client\": \"vim\"}"),
      field: "agents[1].client")
  }

  @Test func test_twoNamesThatGiveOneCommandFileName_areRefused() {
    // "A b" and "a-B" are different strings and the same file name: commline-a-b.md.
    let first = "{\"role\": \"agent\", \"name\": \"A b\", \"client\": \"claude-code\"}"
    let second = "{\"role\": \"agent\", \"name\": \"a-B\", \"client\": \"claude-code\"}"

    expectRefused(plan(agents: "\(head), \(first), \(second)"), field: "agents[2].name")
  }

  @Test func test_aFieldThatIsNotInTheFormat_isRefusedSoATypoIsNotIgnored() {
    expectRefused(
      "{\"family\": \"example\", \"agent\": [], \"agents\": [\(head), \(builder)]}",
      field: "agent")
    expectRefused(
      plan(agents: "\(head), {\"role\": \"agent\", \"name\": \"x\", \"clients\": \"claude-code\"}"),
      field: "agents[1].clients")
  }
}
