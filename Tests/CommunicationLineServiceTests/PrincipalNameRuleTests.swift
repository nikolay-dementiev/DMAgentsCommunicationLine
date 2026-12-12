import CommunicationLineWire
import Testing

struct PrincipalNameRuleTests {
  @Test(arguments: [("o`ps", "x", "family"), ("ops", "a\u{1}b", "name"), ("ops", "x`y", "name")])
  func test_principalCreate_backtickOrControlCharacter_isInvalidName(
    family: String, name: String, field: String
  ) throws {
    let fixture = try ServiceFixture()
    let owner = try fixture.bootstrapOwner()

    let response = fixture.call(
      "principal.create", token: owner,
      ["family": .string(family), "role": .string("agent"), "name": .string(name)])

    #expect(response.failure?.code == .invalidName, "the service refuses it as invalid_name")
    #expect(
      response.failure?.message
        == "\(field) must not contain control, format or line separator characters, or backticks",
      "the message names the field and the rule")
  }
}
