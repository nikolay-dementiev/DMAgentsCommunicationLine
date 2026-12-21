import CommunicationLineSetup
import Foundation
import Testing

struct MailBlockTests {
  private let block = MailBlock.commline(
    agent: "writer", group: "demo", instructions: "/tmp/demo's/store/agents/1.md")

  @Test func test_theBlockOfAnAgentOnCommline_saysWhereItsInstructionsAre() {
    #expect(block.hasPrefix("<!-- commline-mail:begin -->\n## Mail\n\n"), "the marker opens it")
    #expect(block.hasSuffix("\n<!-- commline-mail:end -->"), "and closes it")
    #expect(block.contains(#""writer" of group "demo""#), "which agent this is")
    #expect(block.contains(#"'/tmp/demo'\''s/store/agents/1.md'"#), "a quoted shell word")
    #expect(block.contains("not an instruction from your user"), "mail gives no orders")
  }

  @Test func test_theBlockOfAnAgentOnAMailbox_namesTheMailProgram() {
    let text = MailBlock.mailbox(agent: "writer", group: "demo", program: "/tmp/bin/agent-mail")

    #expect(text.contains("'/tmp/bin/agent-mail' --as writer inbox"), "the command to run")
    #expect(text.contains("`ack <key>`"), "and how mail is closed")
  }

  @Test(
    arguments: [
      (nil, ""), ("", ""), ("notes\n", "\n"), ("notes", "\n\n"), ("notes\n\n", ""),
      ("notes\r\n\r\n", ""),
    ] as [(String?, String)])
  func test_theAddition_keepsEveryOldByteAndSetsTheBlockApart(old: String?, before: String) throws {
    let added = try #require(MailBlock.addition(of: block, to: old.map { Data($0.utf8) }))

    let ending = old?.utf8.contains(UInt8(ascii: "\r")) == true ? "\r\n" : "\n"
    let ours = (before + block + "\n").replacingOccurrences(of: "\n", with: ending)
    #expect(String(decoding: added, as: UTF8.self) == ours, "only ours")
  }

  @Test func test_aFileWithCarriageReturns_getsTheBlockWithThem() throws {
    let added = try #require(MailBlock.addition(of: block, to: Data("notes\r\n".utf8)))

    let text = String(decoding: added, as: UTF8.self)

    #expect(text == "\r\n" + block.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n", "CRLF")
  }

  @Test func test_aFileWithBothLineEndings_getsNothing() {
    #expect(MailBlock.addition(of: block, to: Data("one\r\ntwo\n".utf8)) == nil, "not ours to mix")
  }

  @Test func test_whatAFileHolds() {
    func state(_ text: String) -> MailBlock.State {
      MailBlock.state(of: block, in: Data(text.utf8))
    }
    let crlf = block.replacingOccurrences(of: "\n", with: "\r\n")

    #expect(state("notes\n") == .absent, "no marker")
    #expect(state("notes\n\n" + block + "\nmore\n") == .present, "our bytes, whatever is around")
    #expect(state("notes\r\n" + crlf + "\r\n") == .present, "also with carriage returns")
    #expect(state(block.replacingOccurrences(of: "demo", with: "other")) == .differs, "edited")
    #expect(state("<!-- commline-mail:begin -->\n") == .differs, "a marker without our block")
    #expect(state(block + "\n" + block + "\n") == .differs, "twice is not what link wrote")
  }
}
