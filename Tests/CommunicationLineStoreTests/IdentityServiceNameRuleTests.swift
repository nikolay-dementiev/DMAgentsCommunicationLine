import CommunicationLineApplication
import CommunicationLineDomain
import Testing

@Suite struct IdentityServiceNameRuleTests {
  @Test(arguments: [("o`ps", "x", "family"), ("ops", "x`y", "name"), ("ops", "a\tb", "name")])
  func test_createPrincipal_backtickOrControlCharacter_isRefused(
    family: String, name: String, field: String
  ) throws {
    let fixture = try IdentityFixture()

    #expect(throws: IdentityError.invalidCharacters(field: field)) {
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
}
