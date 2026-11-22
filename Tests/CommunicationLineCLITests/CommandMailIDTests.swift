import CommunicationLineCLI
import CommunicationLineWire
import Foundation
import Testing

/// `commline send --mail-id`, and the Mail-Id in the text of `inbox` and `read`.
struct CommandMailIDTests {
  private let store = ["--store", "/tmp/cl-store"]
  private let given = "9F2C4B7E-1A3D-4E5F-8A6B-0C1D2E3F4A5B"
  private let lower = "9f2c4b7e-1a3d-4e5f-8a6b-0c1d2e3f4a5b"

  private func run(
    _ arguments: [String],
    answer: @escaping @Sendable (WireRequest) throws -> WireResponse = { _ in .success() }
  ) -> (status: Int32, harness: CLIHarness) {
    let harness = CLIHarness(stdin: "tok-0123456789\n", answer: answer)
    return (harness.run(store + arguments), harness)
  }

  private func answer(id: String?, mailID: String?) -> WireResponse {
    var fields: [String: WireValue] = ["version": .integer(1)]
    if let id { fields["id"] = .string(id) }
    if let mailID { fields["mail_id"] = .string(mailID) }
    return .success(.object(fields))
  }

  private let sendLine = ["send", "--to", "p1", "--subject", "s", "--body", "b"]

  @Test func test_send_sendsTheMailIDAsWritten_andOnlyWhenGiven() {
    let with = run(sendLine + ["--mail-id", given]) { _ in self.answer(id: "m1", mailID: lower) }
    let without = run(sendLine) { _ in self.answer(id: "m1", mailID: "m1") }

    #expect(
      with.harness.connection.requests.first?.arguments["mail_id"] == .string(given),
      "the Mail-Id goes to the service as it was typed, not changed by the command")
    #expect(
      without.harness.connection.requests.first?.arguments["mail_id"] == nil,
      "without --mail-id no mail_id is sent: the command never makes one up")
    #expect(with.status == 0 && without.status == 0, "both succeed")
  }

  @Test func test_send_withAMailID_theServiceMustHaveHonouredIt() {
    let missing = run(sendLine + ["--mail-id", given]) { _ in self.answer(id: "m7", mailID: nil) }
    let other = run(sendLine + ["--mail-id", given]) { _ in self.answer(id: "m7", mailID: "m7") }

    for (name, outcome) in [("no mail_id", missing), ("another mail_id", other)] {
      #expect(
        outcome.status == CommandExitStatus.protocolError.rawValue,
        "\(name): the answer does not carry the Mail-Id, exit 8")
      #expect(
        outcome.harness.standardError.contains("m7"),
        "\(name): the message names the id the message was stored under")
      #expect(
        outcome.harness.standardError.contains("older"),
        "\(name): the message says the service is older: \(outcome.harness.standardError)")
      #expect(outcome.harness.connection.requests.count == 1, "\(name): no retry")
      #expect(outcome.harness.standardOutput.isEmpty, "\(name): no id is printed as a success")
    }
  }

  @Test func test_send_withoutAMailID_anOlderServiceAnswerIsStillAccepted() {
    let outcome = run(sendLine) { _ in self.answer(id: "m1", mailID: nil) }

    #expect(outcome.status == 0, "nothing was asked of the service, nothing is checked")
    #expect(outcome.harness.standardOutput == "m1\n", "the id is printed")
  }

  @Test func test_send_theMailIDFailures_areInvalidInput() {
    for code in [WireErrorCode.duplicateMailID, .invalidMailID] {
      let outcome = run(sendLine + ["--mail-id", given]) { _ in
        .failure(code: code, message: "refused")
      }

      #expect(
        outcome.status == CommandExitStatus.invalidInput.rawValue,
        "\(code.rawValue) exits with 7")
      #expect(outcome.harness.standardError.contains(code.rawValue), "the code is named")
    }
  }

  @Test func test_send_withJSON_printsTheDocumentAsTheServiceSentIt() {
    let document = WireValue.object([
      "version": .integer(1), "id": .string("m1"), "mail_id": .string(lower),
    ])

    let outcome = run(["--json"] + sendLine + ["--mail-id", given]) { _ in .success(document) }

    #expect(
      outcome.harness.standardOutput == #"{"id":"m1","mail_id":"\#(lower)","version":1}"# + "\n",
      "the same object the wire carried")
  }

  @Test func test_inbox_listsTheMailIDAsTheFifthColumn_whateverTheSubjectHolds() {
    let page = WireValue.object([
      "version": .integer(1),
      "entries": .array([
        .object([
          "id": .string("m1"), "mail_id": .string(lower), "sender": .string("p1"),
          "subject": .string("a\tb"), "created_at_ms": .integer(1_800_000_000_000),
        ])
      ]), "next": .null,
    ])

    let outcome = run(["inbox"]) { _ in .success(page) }

    let line = outcome.harness.standardOutput.split(separator: "\n").first.map(String.init) ?? ""
    let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
    #expect(columns.count == 5, "five columns even when the subject held a tab: \(columns)")
    #expect(columns.last.map(String.init) == lower, "the Mail-Id is the last, after the subject")
    #expect(columns.first.map(String.init) == "m1", "the first column is still the message id")
  }

  @Test func test_read_showsTheMailIDLineAfterTheSubject_beforeTheBody() {
    let message = WireValue.object([
      "version": .integer(1), "id": .string("m1"), "mail_id": .string(lower),
      "sender": .string("p1"), "family": .string("A"), "recipients": .array([.string("p2")]),
      "subject": .string("hello"), "body": .string("line one\nline two"),
      "created_at_ms": .integer(1_800_000_000_000),
    ])

    let outcome = run(["read", "m1"]) { _ in .success(message) }

    #expect(
      outcome.harness.standardOutput
        == "From: p1\nTo: p2\nSubject: hello\nMail-Id: \(lower)\n\nline one\nline two\n",
      "the headers, the Mail-Id line, an empty line, the body")
  }
}
