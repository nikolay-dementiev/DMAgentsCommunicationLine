import Foundation
import Testing

/// The pages that describe `whoami` and `inbox --all` say what the 0.2 release says they do.
struct WhoAmIPageTests {
  private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

  private static func page(_ path: String) throws -> String {
    try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
  }

  @Test func test_theJSONPage_linksTheWhoamiDocument() throws {
    let text = try Self.page("docs/json.md")

    #expect(
      text.contains("agent-documents.md#whoami"), "json.md points at the whoami document")
  }

  @Test func test_theAccessAndServicePages_sayWhatWhoamiAnswersAndWhatItLeavesOut() throws {
    let access = try Self.page("docs/access.md")
    let service = try Self.page("docs/service.md")

    #expect(access.contains("`whoami`"), "access.md names whoami")
    #expect(
      access.contains("never names another principal"),
      "access.md says the rights part shows nothing about other principals")
    #expect(service.contains("`whoami`"), "service.md lists the operation")
    #expect(
      service.contains("any token"), "service.md says every kind of token may ask whoami")
  }

  @Test func test_theReleaseNotes_describeWhoamiInboxAllAndTheVersionPairing() throws {
    let text = try Self.page("docs/release-notes-0.2.md").split(whereSeparator: \.isWhitespace)
      .joined(separator: " ").replacingOccurrences(of: "`", with: "")

    #expect(text.contains("commline whoami"), "the notes name the command")
    #expect(text.contains("commline inbox --all"), "the notes name the option")
    #expect(
      text.contains(
        "commline and commline-service are installed together; a newer commline cannot run the "
          + "family migrate preflight against an older service"),
      "the notes say the two programs are installed together")
  }

  @Test func test_theWhoamiPage_documentsTheRightsPartAndTheKinds() throws {
    let text = try Self.page("docs/agent-documents.md")

    #expect(text.contains("### whoami"), "a section for the document")
    #expect(text.contains("| kind `principal` |"), "the operations of a principal")
    #expect(text.contains("| kind `owner` |"), "the operations of the owner")
    #expect(text.contains("| kind `observer` |"), "the operations of the observer")
    #expect(text.contains("`rights.read_grants[].target_kind`"), "the grant fields")
  }
}
