import CommunicationLineWire
import Darwin
import Foundation
import Testing

/// `presence.report` writes the row of the token's principal and no other.
struct DispatcherPresenceTests {
  private let fixture: ServiceFixture
  private let owner: String
  private let alpha: (id: String, token: String)
  private let beta: (id: String, token: String)
  private let raw: RawFile

  init() throws {
    fixture = try ServiceFixture()
    owner = try fixture.bootstrapOwner()
    alpha = try fixture.enrol(owner: owner, family: "A", name: "alpha")
    beta = try fixture.enrol(owner: owner, family: "B", name: "beta")
    raw = try RawFile(folder: fixture.folder)
  }

  private func arguments(_ changes: [String: WireValue] = [:]) -> [String: WireValue] {
    [
      "client": .string("some-client"), "coverage": .string("turn_end"),
      "session_id": .string("s1"), "state": .string("open"), "turn": .string("busy"),
      "client_pid": .integer(Int64(getpid())),
    ].merging(changes) { $1 }
  }

  private func rows() throws -> String {
    try raw.text("SELECT ifnull(group_concat(principal || ':' || notify), '') FROM presence")
  }

  @Test func test_report_writesTheRowOfTheCallerAndRecordsItWithoutTargets() throws {
    let response = fixture.call("presence.report", token: alpha.token, arguments())

    #expect(response.result == .object([:]), "empty")
    #expect(try rows() == "\(alpha.id):0", "the caller's row, not told by default")
    #expect(
      try raw.text("SELECT outcome || targets FROM activity WHERE operation = 'presence.report'")
        == "ok[]", "recorded, no targets")
  }

  @Test func test_report_namingAPrincipal_isRefused() throws {
    let response = fixture.call(
      "presence.report", token: alpha.token, arguments(["principal": .string(beta.id)]))

    #expect(response.failure?.code == .badRequest)
    #expect(try rows() == "", "no row for anybody")
  }

  @Test(arguments: [
    ["coverage": WireValue.string("resume")], ["state": .string("gone")],
    ["turn": .string("waiting")], ["notify": .string("yes")], ["client_pid": .integer(1)],
    ["client_pid": .null], ["client": .null], ["session_id": .integer(4)],
  ])
  func test_report_refusesABadValue(_ change: [String: WireValue]) throws {
    let response = fixture.call("presence.report", token: alpha.token, arguments(change))

    #expect(response.failure?.code == .badRequest, "\(change)")
    #expect(try rows() == "", "\(change): nothing stored")
  }

  @Test func test_report_isForAPrincipalToken() throws {
    let response = fixture.call("presence.report", token: owner, arguments())

    #expect(response.failure?.code == .agentRequired)
  }
}
