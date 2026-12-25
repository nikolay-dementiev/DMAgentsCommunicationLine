import CommunicationLineCLI
import Darwin
import Foundation
import Testing

private final class Said: @unchecked Sendable {
  var text = ""
}

private struct Lost: Error {}

/// What the person sees of the error output of `mail-hook` while `setup link` runs it.
struct MailHookTests {
  private static let firstStart =
    "mail-hook: cursor /boxes/writer.seen does not exist; every entry is shown\n"
  private static let real =
    "mail-hook: cursor /boxes/writer.seen is not a line number; every entry is shown\n"

  private func hook(
    writing text: String, then outcome: Result<Int32, Lost>, to said: Said
  ) -> MailHook {
    MailHook(program: "/bin/mail-hook", say: { said.text += String(decoding: $0, as: UTF8.self) }) {
      _, _, errors in
      _ = text.utf8CString.withUnsafeBufferPointer { write(errors, $0.baseAddress, $0.count - 1) }
      return try outcome.get()
    }
  }

  @Test func test_theFirstStartNotice_isLeftOut_andEveryOtherLineIsShown() throws {
    let said = Said()
    let text = Self.firstStart + Self.real + Self.firstStart + "mail-hook: it is bound already\n"

    let status = try hook(writing: text, then: .success(1), to: said).mailHook(["bind"])

    #expect(status == 1, "the status of the program")
    #expect(said.text == Self.real + "mail-hook: it is bound already\n", "\(said.text)")
  }

  @Test func test_aProgramThatIsLost_stillHasItsLinesShown() {
    let said = Said()

    #expect(throws: Lost.self, "the failure reaches the caller") {
      _ = try hook(writing: Self.real, then: .failure(Lost()), to: said).mailHook(["bind"])
    }
    #expect(said.text == Self.real, "\(said.text)")
  }
}
