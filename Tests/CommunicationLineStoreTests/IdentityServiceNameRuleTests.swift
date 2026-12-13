import CommunicationLineApplication
import CommunicationLineDomain
import Foundation
import Testing

@Suite struct IdentityServiceNameRuleTests {
  @Test(arguments: [
    ("o`ps", "x", "family"), ("ops", "x`y", "name"), ("ops", "a\tb", "name"),
    ("o@ps", "x", "family"), ("o$ps", "x", "family"), ("ops", "x@y", "name"), ("ops", "$1", "name"),
  ])
  func test_createPrincipal_backtickOrControlCharacter_isRefused(
    family: String, name: String, field: String
  ) throws {
    let fixture = try IdentityFixture()
    let found = try #require(
      DisplayNameRule.firstRefused(in: field == "family" ? family : name))

    #expect(throws: IdentityError.invalidCharacters(field: field, found: found)) {
      _ = try fixture.service.createPrincipal(
        family: family, role: "agent", displayName: name, ownerToken: fixture.owner)
    }
  }

  @Test func test_createPrincipal_refusal_storesNothing() throws {
    let fixture = try IdentityFixture()

    _ = try? fixture.service.createPrincipal(
      family: "ops", role: "agent", displayName: "x`y", ownerToken: fixture.owner)

    #expect(
      try fixture.raw().integer("SELECT COUNT(*) FROM principals") == 0,
      "a refused name creates no principal")
  }

  @Test func test_createPrincipal_trimmedWhitespace_isStillAccepted() throws {
    let fixture = try IdentityFixture()

    let principal = try fixture.service.createPrincipal(
      family: " ops\n", role: "agent", displayName: "x ", ownerToken: fixture.owner)

    #expect(principal.family == "ops", "the stored family is trimmed")
    #expect(principal.displayName == "x", "the stored name is trimmed")
  }

  @Test(arguments: [
    ("", false), ("  \n", false), ("a`b", true), ("a\tb", true), ("a@b", true), ("$1", true),
  ])
  func test_createPrincipal_anEmptyOrUnsafeLabel_isRefused(label: String, unsafe: Bool) throws {
    let fixture = try IdentityFixture()
    let refusal: IdentityError =
      DisplayNameRule.firstRefused(in: label.trimmingCharacters(in: .whitespacesAndNewlines)).map {
        .invalidCharacters(field: "role", found: $0)
      }
      ?? .invalidName(field: "role")
    #expect((refusal != .invalidName(field: "role")) == unsafe, "the case is the one meant")

    #expect(throws: refusal) {
      _ = try fixture.service.createPrincipal(
        family: "ops", role: label, displayName: "x", ownerToken: fixture.owner)
    }
  }

  @Test(arguments: [nil, "reviewer", " planning lead "])
  func test_createPrincipal_anyOtherLabelOrNone_isStored(label: String?) throws {
    let fixture = try IdentityFixture()

    let principal = try fixture.service.createPrincipal(
      family: "ops", role: label, displayName: "x", ownerToken: fixture.owner)

    let trimmed = label?.trimmingCharacters(in: .whitespaces)
    #expect(principal.role == trimmed, "the label as it is kept")
    #expect(
      try fixture.raw().text("SELECT role FROM principals") == trimmed ?? "", "and as it is stored")
  }
}
