import CommunicationLineCLI
import CommunicationLineWire
import Darwin
import Foundation
import Testing

/// `starter issue` and `starter revoke` handle their token as the observer commands do.
struct StarterCommandTests {
  private static let secret = "the-starter-token-0123456789"
  private let store = ["--store", "/tmp/cl-store"]

  private func run(_ arguments: [String], answer: WireValue? = nil) -> (
    status: Int32, harness: CLIHarness
  ) {
    let reply = answer ?? .object(["token": .string(Self.secret)])
    let harness = CLIHarness(stdin: "tok-0123456789\n", answer: { _ in .success(reply) })
    return (harness.run(store + arguments), harness)
  }

  @Test func test_starterIssue_writesThePrivateTokenFile_andPrintsOnlyItsPath() throws {
    let target = "/tmp/clst-" + UUID().uuidString.prefix(8).lowercased()
    defer { unlink(target) }

    let outcome = run(["starter", "issue", "--token-out", target])

    #expect(outcome.status == 0, "it succeeds: \(outcome.harness.standardError)")
    #expect(
      outcome.harness.connection.requests.map(\.operation) == ["starter.issue"],
      "one starter.issue request")
    #expect(
      try String(contentsOfFile: target, encoding: .utf8) == Self.secret + "\n",
      "the file holds the token")
    var info = stat()
    #expect(stat(target, &info) == 0, "the file can be inspected")
    #expect(info.st_mode & 0o777 == 0o600, "only the owner can read it")
    #expect(outcome.harness.standardOutput == "token file: \(target)\n", "the path only")
  }

  @Test func test_starterRevoke_sendsStarterRevoke_withNoArguments() {
    let outcome = run(["starter", "revoke"], answer: .object(["outcome": .string("ok")]))

    #expect(outcome.status == 0, "it succeeds: \(outcome.harness.standardError)")
    #expect(
      outcome.harness.connection.requests.map(\.operation) == ["starter.revoke"],
      "one starter.revoke request")
    #expect(outcome.harness.connection.requests.first?.arguments.isEmpty == true, "no arguments")
  }
}
