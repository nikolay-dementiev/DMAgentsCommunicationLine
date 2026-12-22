import CommunicationLineSetup
import Foundation
import Testing

/// Saves over the file once, just before the first exchange, as an editor of the person would.
private final class Editor: @unchecked Sendable {
  private var saved = false
  let answer: Int32?

  /// `answer` is returned instead of exchanging, as a volume without the exchange does.
  init(answer: Int32? = nil) { self.answer = answer }

  func exchange(_ beside: String, _ path: String) -> Int32 {
    if !saved {
      saved = true
      do {
        try Data("saved meanwhile\n".utf8).write(to: URL(fileURLWithPath: path))
      } catch {
        return EIO
      }
    }
    return answer ?? PersonFileWriter.swap(beside, path)
  }
}

struct PersonFileWriterTests {
  private let fixture: SetupFixture
  private let file: URL

  init() throws {
    fixture = try SetupFixture()
    file = fixture.home.appendingPathComponent("work/CLAUDE.local.md")
    try fixture.write("old\n", to: file, mode: 0o644)
  }

  private func text() throws -> String { try String(contentsOf: file, encoding: .utf8) }

  private func names() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
      .sorted()
  }

  private func mode(_ url: URL) throws -> Int? {
    try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
  }

  private func write(
    _ data: String, over expected: String?, to url: URL, with writer: PersonFileWriter = .init()
  ) throws {
    try writer.write(
      Data(data.utf8), to: url.path, over: expected.map { Data($0.utf8) }, temporary: ".link.tmp")
  }

  @Test func test_aFile_isReplacedAndKeepsItsMode() throws {
    try write("new\n", over: "old\n", to: file)

    #expect(try text() == "new\n", "the new bytes")
    #expect(try mode(file) == 0o644, "who could read it still can")
    #expect(try names() == ["CLAUDE.local.md"], "nothing is left beside it")
  }

  @Test func test_aNewFile_isForTheOwnerAlone() throws {
    let other = file.deletingLastPathComponent().appendingPathComponent("new.md")

    try write("new\n", over: nil, to: other)

    #expect(try mode(other) == 0o600, "nobody else reads it")
  }

  @Test(arguments: ["something else\n", nil])
  func test_aFileThatIsNotWhatWasRead_staysAsItIs(expected: String?) throws {
    #expect(throws: PersonFileWriter.Failure.changed(file.path), "said so") {
      try write("new\n", over: expected, to: file)
    }

    #expect(try text() == "old\n", "the bytes that were there")
    #expect(try mode(file) == 0o644, "and their mode")
    #expect(try names() == ["CLAUDE.local.md"], "nothing is left beside it")
  }

  @Test func test_aVolumeThatCannotExchange_isReadOnceMoreAndReplaced() throws {
    let writer = PersonFileWriter(exchange: { _, _ in ENOTSUP })

    #expect(throws: PersonFileWriter.Failure.changed(file.path), "still compared") {
      try write("new\n", over: "other\n", to: file, with: writer)
    }
    try write("new\n", over: "old\n", to: file, with: writer)

    #expect(try text() == "new\n", "replaced by a rename")
    #expect(try mode(file) == 0o644, "with its mode")
    #expect(try names() == ["CLAUDE.local.md"], "nothing is left beside it")
  }

  @Test(arguments: [nil, ENOTSUP] as [Int32?])
  func test_aSaveJustBeforeTheWrite_isKept(answer: Int32?) throws {
    let editor = Editor(answer: answer)
    let writer = PersonFileWriter(exchange: { editor.exchange($0, $1) })

    #expect(throws: PersonFileWriter.Failure.changed(file.path), "not what was read") {
      try write("new\n", over: "old\n", to: file, with: writer)
    }

    #expect(try text() == "saved meanwhile\n", "what the person saved is at the path")
    #expect(try names() == ["CLAUDE.local.md"], "nothing is left beside it")
  }

  @Test func test_aLink_isNotWrittenThrough() throws {
    let link = file.deletingLastPathComponent().appendingPathComponent("link.md")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)

    #expect(throws: PersonFileWriter.Failure.self, "a link is not the file that was read") {
      try write("new\n", over: "old\n", to: link)
    }

    #expect(try text() == "old\n", "untouched")
    #expect(try names() == ["CLAUDE.local.md", "link.md"], "and the link stays a link")
    #expect(
      try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == file.path,
      "to the same file")
  }
}
