import CommunicationLineDomain
import CommunicationLineStart
import Darwin
import Foundation
import Testing

/// The files of the runner: private, replaced in one step, never through a link.
final class StartFolderTests {
  private let store: URL
  private var complaints: [String] = []

  init() throws {
    store = URL(
      fileURLWithPath: "/tmp/clf-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: false)
  }

  deinit { try? FileManager.default.removeItem(at: store) }

  private var folder: String { store.path + "/start" }

  private func open() throws -> StartFolder? {
    try StartFolder.open(
      storeFolder: store, now: { Date(timeIntervalSince1970: 1_800_000_000) },
      complain: { self.complaints.append($0) })
  }

  private func mode(_ path: String) -> mode_t {
    var status = stat()
    return lstat(path, &status) == 0 ? status.st_mode & 0o777 : 0
  }

  private func text(_ name: String) throws -> String {
    try String(contentsOfFile: folder + "/" + name, encoding: .utf8)
  }

  @Test func test_theFolderAndItsFiles_areForTheAccountAlone() throws {
    let files = try #require(try open())

    try files.write(7)
    try files.write([:], stopped: false, at: Date())
    files.note("posted", agent: PrincipalID("a"), start: 7)

    #expect(mode(folder) == 0o700, "the folder")
    for name in ["lock", "journal", "state.json", "start.log"] {
      #expect(mode(folder + "/" + name) == 0o600, "\(name)")
    }
    #expect(try text("start.log") == "1800000000000 posted agent=a start=7\n", "ids only")
  }

  @Test func test_aSecondRunner_getsNothing_untilTheFirstIsGone() throws {
    var first = try open()
    try first?.write(3)

    #expect(try open() == nil, "one runner a store")
    #expect(try text("journal") == "3", "and it touched nothing")

    first = nil
    #expect(try open() != nil, "free again")
  }

  @Test func test_theJournal_isReadBack_andCleared() throws {
    let files = try #require(try open())

    #expect(files.read() == nil, "nothing yet")
    try files.write(12)
    #expect(files.read() == 12, "written")
    try files.clear()
    try files.clear()
    #expect(files.read() == nil, "gone, also when cleared twice")
  }

  @Test func test_aJournalThatCannotBeRead_isAnEmptyOne_andTheLogSaysSo() throws {
    let files = try #require(try open())
    try Data("x".utf8).write(to: URL(fileURLWithPath: folder + "/journal"))

    #expect(files.read() == nil, "empty")
    #expect(try text("start.log").contains("journal_unreadable"), "noted")
  }

  @Test func test_nothingIsReadOrWrittenThroughALink() throws {
    let files = try #require(try open())
    let target = store.path + "/elsewhere"
    try Data("99".utf8).write(to: URL(fileURLWithPath: target))
    for name in ["journal", "start.log"] {
      #expect(symlink(target, folder + "/" + name) == 0, "a link in place of \(name)")
    }

    #expect(files.read() == nil, "not followed")
    files.note("posted", agent: nil, start: nil)
    try files.write(5)

    #expect(try String(contentsOfFile: target, encoding: .utf8) == "99", "untouched")
    #expect(!complaints.isEmpty, "a log that cannot be written is said elsewhere")
  }

  @Test func test_aLinkInPlaceOfTheFolder_isRefused() throws {
    let other = store.path + "/other"
    try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: false)
    #expect(symlink(other, folder) == 0, "a link")

    #expect(throws: StartFileError.self) { try self.open() }
  }

  @Test func test_theStateIsReadBack_andIsUnknownAfterAMinute() throws {
    let files = try #require(try open())
    let written = Date(timeIntervalSince1970: 1_800_000_000)
    let held = AgentStatus(.held, "limit")
    try files.write([PrincipalID("a"): held], stopped: true, at: written)

    let fresh = try StartStateReading.read(storeFolder: store, now: written + 60)
    let stale = try StartStateReading.read(storeFolder: store, now: written + 61)

    #expect(fresh?.agents == [PrincipalID("a"): held], "as written")
    #expect(fresh?.stopped == true, "the stop")
    #expect(fresh?.status(of: PrincipalID("a")) == held, "an agent in the file")
    #expect(fresh?.status(of: PrincipalID("b")) == AgentStatus(.off), "and one that is not")
    #expect(stale?.status(of: PrincipalID("a")) == AgentStatus(.unknown), "an old file")
    #expect(stale?.agents == nil, "says nothing about now")
  }

  @Test func test_aStateOfALaterRunner_isAHold_andNoFileIsNil() throws {
    #expect(try StartStateReading.read(storeFolder: store, now: Date()) == nil, "no file")
    _ = try open()
    try Data(
      #"{"version":1,"written_at_ms":1800000000000,"stopped":false,"agents":{"a":{"state":"new"}}}"#
        .utf8
    ).write(to: URL(fileURLWithPath: folder + "/state.json"))

    let read = try StartStateReading.read(
      storeFolder: store, now: Date(timeIntervalSince1970: 1_800_000_000))

    #expect(read?.agents?[PrincipalID("a")]?.state == .held, "read as held")
  }
}
