import CommunicationLineCLI
import CommunicationLineWire
import Foundation
import Testing

/// `autostart allow | disallow | rights` over the `start_rule` operations.
struct AutostartCommandTests {
  private let store = ["--store", "/tmp/cl-store"]

  private func run(_ arguments: [String], answer: WireValue) -> (
    status: Int32, harness: CLIHarness
  ) {
    let harness = CLIHarness(stdin: "tok-0123456789\n", answer: { _ in .success(answer) })
    return (harness.run(store + arguments), harness)
  }

  @Test(arguments: [
    ("--from-principal", "source_principal", "p2"), ("--from-family", "source_family", "B"),
  ])
  func test_allow_sendsTheAgentTheSourceAndTheKindWake(
    option: String, argument: String, value: String
  ) {
    let outcome = run(
      ["autostart", "allow", "--agent", "p1", option, value],
      answer: .object(["id": .integer(3)]))

    #expect(outcome.status == 0, "it succeeds: \(outcome.harness.standardError)")
    let request = outcome.harness.connection.requests.first
    #expect(request?.operation == "start_rule.add", "the operation")
    #expect(
      request?.arguments == [
        "agent": .string("p1"), argument: .string(value), "kind": .string("wake"),
      ], "the arguments")
    #expect(outcome.harness.standardOutput == "3\n", "the id of the rule")
  }

  @Test(arguments: [
    ["--agent", "p1"], ["--agent", "p1", "--from-principal", "p2", "--from-family", "B"],
    ["--from-family", "B"],
  ])
  func test_allow_needsTheAgentAndExactlyOneSource(options: [String]) {
    let outcome = run(["autostart", "allow"] + options, answer: .object([:]))

    #expect(outcome.status != 0, "refused: \(options)")
    #expect(outcome.harness.connection.requests.isEmpty, "nothing is sent")
  }

  @Test func test_disallow_sendsTheID() {
    let outcome = run(["autostart", "disallow", "3"], answer: .object([:]))

    #expect(outcome.status == 0, "it succeeds: \(outcome.harness.standardError)")
    let request = outcome.harness.connection.requests.first
    #expect(request?.operation == "start_rule.remove", "the operation")
    #expect(request?.arguments == ["id": .integer(3)], "the arguments")
  }

  @Test func test_rights_printsOneLineForEachRule() {
    func rule(_ id: Int64, revoked: WireValue) -> WireValue {
      .object([
        "id": .integer(id), "agent": .string("p1"), "source_kind": .string("family"),
        "source": .string("B"), "kind": .string("wake"), "created_at_ms": .integer(5),
        "revoked_at_ms": revoked,
      ])
    }

    let outcome = run(
      ["autostart", "rights", "--agent", "p1"],
      answer: .object(["rules": .array([rule(1, revoked: .integer(9)), rule(2, revoked: .null)])]))

    #expect(outcome.status == 0, "it succeeds: \(outcome.harness.standardError)")
    #expect(
      outcome.harness.connection.requests.first?.arguments == ["agent": .string("p1")],
      "the agent is asked for")
    #expect(
      outcome.harness.standardOutput == "1\tp1\tfamily:B\twake\t9\n2\tp1\tfamily:B\twake\t\n",
      "id, agent, source, kind, when revoked")
  }
}
