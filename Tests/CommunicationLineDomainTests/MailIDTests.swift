import CommunicationLineDomain
import Testing

/// The form of a Mail-Id, decided without a store.
@Suite struct MailIDTests {
  private let valid = "9f2c4b7e-1a3d-4e5f-8a6b-0c1d2e3f4a5b"

  @Test func test_parsing_aUUIDInEitherCase_givesTheLowerCaseForm() throws {
    #expect(try MailID(parsing: valid).rawValue == valid, "lower case is kept")
    #expect(try MailID(parsing: valid.uppercased()).rawValue == valid, "upper case is lowered")
    #expect(
      try MailID(parsing: "9F2c4B7e-1A3d-4e5F-8a6B-0c1D2e3F4a5b").rawValue == valid,
      "mixed case is lowered")
  }

  @Test func test_parsing_everyMalformedForm_isRefused() {
    let malformed = [
      "", String(valid.dropLast()), valid + "0", valid + "\n", " " + valid, valid + " ",
      "{" + valid + "}", valid.replacingOccurrences(of: "-", with: ""),
      "9f2c4b7e1-a3d-4e5f-8a6b-0c1d2e3f4a5b", "9f2c4b7e-1a3d-4e5f-8a6b-0c1d2e3f4a5g",
      "9f2c4b7e-1a3d-4e5f-8a6b-0c1d2e3f4a5é", "٩f2c4b7e-1a3d-4e5f-8a6b-0c1d2e3f4a5b",
    ]
    for text in malformed {
      #expect(throws: MessageError.invalidMailID, "\(text.debugDescription) is refused") {
        _ = try MailID(parsing: text)
      }
    }
  }

  @Test func test_aMailIDAssignedToAMessage_isLowerCase_whateverTheIdentifierSourceReturns() {
    let assigned = MailID(assignedTo: MessageID("ABCDEF-12"))

    #expect(assigned.rawValue == "abcdef-12", "an upper case message id cannot split the index")
  }
}
