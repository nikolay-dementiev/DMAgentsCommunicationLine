import CommunicationLineWire
import Testing

struct PrincipalNameRuleTests {
  @Test(arguments: [
    ("o`ps", "x", "agent", "family", "`"), ("ops", "a\u{1}b", "agent", "name", "U+0001"),
    ("ops", "x`y", "agent", "name", "`"), ("o@ps", "x", "agent", "family", "@"),
    ("ops", "x$y", "agent", "name", "$"), ("ops", "x", "a@b", "role", "@"),
    ("ops", "x", "$ARGUMENTS", "role", "$"),
  ])
  func test_principalCreate_aRefusedCharacter_isInvalidName_namingFieldAndCharacter(
    family: String, name: String, role: String, field: String, found: String
  ) throws {
    let fixture = try ServiceFixture()
    let owner = try fixture.bootstrapOwner()

    let response = fixture.call(
      "principal.create", token: owner,
      ["family": .string(family), "role": .string(role), "name": .string(name)])

    #expect(response.failure?.code == .invalidName, "the service refuses it as invalid_name")
    #expect(
      response.failure?.message
        == "\(field) must not contain control, format or line separator characters, backticks, @ or $ (found \(found))",
      "the message names the field, the rule and the character")
  }
}
