import CommunicationLineDomain
import CommunicationLineStart
import CryptoKit
import Darwin
import Foundation
import Testing

/// One file per session, written by the hook's call and read by the starter.
final class SessionFilesTests {
  private let store: URL

  init() throws {
    store = URL(
      fileURLWithPath: "/tmp/clf-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: false)
  }

  deinit { try? FileManager.default.removeItem(at: store) }

  private var folder: String { store.path + "/start/sessions" }
  private var files: SessionFiles { SessionFiles(storeFolder: store) }

  private func record(
    _ session: String = "s-1", agent: String = "a", pid: Int32 = 100, started: Int64 = 7,
    end: TurnEnd? = .finished
  ) -> SessionRecord {
    SessionRecord(
      agent: PrincipalID(agent), consent: 3, sessionID: session,
      process: ClientProcess(id: pid, startMilliseconds: started),
      turn: end == nil ? .busy : .idle, end: end,
      since: Date(timeIntervalSince1970: 1_800_000_000), background: .none, permissions: .asked,
      inbox: "/tmp/inbox-1")
  }

  private func name(_ session: String) -> String {
    SHA256.hash(data: Data(session.utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
  }

  private func mode(_ path: String) -> mode_t {
    var status = stat()
    return lstat(path, &status) == 0 ? status.st_mode & 0o777 : 0
  }

  private func listed() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder).sorted()
  }

  @Test func test_aRecord_isReadBack_fromAPrivateFileNamedByADigest() throws {
    try files.write(record())

    #expect(try files.listing().records == [record()], "all of it comes back")
    #expect(try listed() == [name("s-1")], "the session id is not the name")
    #expect(mode(folder) == 0o700 && mode(store.path + "/start") == 0o700, "private folders")
    #expect(mode(folder + "/" + name("s-1")) == 0o600, "a private file")
  }

  @Test func test_aNewSessionOfTheSameProcess_takesThePlaceOfTheOld() throws {
    try files.write(record("s-1"))
    try files.write(record("s-2"))

    #expect(try files.listing().records.map(\.sessionID) == ["s-2"], "one process, one session")
  }

  @Test func test_anotherProcess_orTheSameIdStartedLater_keepsItsOwnFile() throws {
    try files.write(record("s-1", pid: 100, started: 7))
    try files.write(record("s-2", pid: 101, started: 7))
    try files.write(record("s-3", pid: 100, started: 8))

    #expect(try files.listing().records.count == 3, "three processes, three files")
  }

  @Test func test_removing_takesOneSession_orAllOfOneAgent() throws {
    try files.write(record("s-1", agent: "a", pid: 1))
    try files.write(record("s-2", agent: "a", pid: 2))
    try files.write(record("s-3", agent: "b", pid: 3))

    try files.remove(sessionID: "s-1")
    try files.remove(sessionID: "never-there")
    #expect(
      try files.listing().records.map(\.sessionID).sorted() == ["s-2", "s-3"], "one session")

    try files.removeAll(of: PrincipalID("a"))
    #expect(try files.listing().records.map(\.sessionID) == ["s-3"], "all of one agent")
  }

  @Test func test_whatIsNoRecordOfOurs_isListedAsUnusable_andNeverRead() throws {
    try files.write(record("s-1"))
    let outside = store.path + "/outside.json"
    try FileManager.default.copyItem(atPath: folder + "/" + name("s-1"), toPath: outside)
    try FileManager.default.createSymbolicLink(
      atPath: folder + "/link.json", withDestinationPath: outside)
    try Data("{}".utf8).write(to: URL(fileURLWithPath: folder + "/broken.json"))
    try FileManager.default.copyItem(atPath: outside, toPath: folder + "/open.json")
    chmod(folder + "/open.json", 0o644)

    let listing = try files.listing()

    #expect(listing.records.map(\.sessionID) == ["s-1"], "only the record of ours")
    #expect(
      listing.unusable.sorted() == ["broken.json", "link.json", "open.json"], "the others, by name")
    try files.discard(listing)
    #expect(try listed() == [name("s-1")], "and they can be removed")
    #expect(FileManager.default.fileExists(atPath: outside), "not what a link points at")
  }

  @Test func test_aFolderThatIsALink_isNeitherWrittenNorRead() throws {
    let elsewhere = store.path + "/elsewhere"
    try FileManager.default.createDirectory(atPath: elsewhere, withIntermediateDirectories: false)
    try FileManager.default.createDirectory(
      atPath: store.path + "/start", withIntermediateDirectories: false)
    try FileManager.default.createSymbolicLink(atPath: folder, withDestinationPath: elsewhere)

    #expect(throws: StartFileError.self, "no write through a link") { try files.write(record()) }
    #expect(throws: StartFileError.self, "no read either") { try files.listing() }
    #expect(
      try FileManager.default.contentsOfDirectory(atPath: elsewhere).isEmpty, "nothing landed")
  }

  /// No process has this number: it is above the highest the system gives.
  private let gone = 999_999

  private func leftover(_ session: String, writer: Int, agent: String) throws -> String {
    try files.write(record(session, agent: agent, pid: 1))
    let path = folder + "/" + name(session)
    let temporary = path + ".\(writer).new"
    try FileManager.default.moveItem(atPath: path, toPath: temporary)
    return name(session) + ".\(writer).new"
  }

  @Test func test_whatAKilledWriterLeft_isRemoved_andNotWhatALivingOneWrites() throws {
    _ = try leftover("s-1", writer: gone, agent: "a")
    let living = try leftover("s-2", writer: Int(getpid()), agent: "a")

    try files.removeLeftovers()

    #expect(try listed() == [living], "only the one whose writer is gone")
  }

  @Test func test_removingAnAgent_takesItsHalfWrittenFiles_andTheUnreadableOnesLeftBehind()
    throws
  {
    _ = try leftover("s-1", writer: Int(getpid()), agent: "a")
    let other = try leftover("s-2", writer: Int(getpid()), agent: "b")
    try Data("{".utf8).write(to: URL(fileURLWithPath: folder + "/x.json.\(gone).new"))

    try files.removeAll(of: PrincipalID("a"))

    #expect(try listed() == [other], "nothing of the agent, and no address nobody owns")
  }

  @Test func test_aFileWrittenAgainSinceItWasRead_isNotRemoved() throws {
    try files.write(record("s-1"))
    try Data("{}".utf8).write(to: URL(fileURLWithPath: folder + "/broken.json"))
    let listing = try files.listing()
    // Written beside the old file and renamed over it, so the old one still holds its number.
    try files.write(record("s-1", end: nil))
    try Data("[]".utf8).write(
      to: URL(fileURLWithPath: folder + "/broken.json"), options: .atomic)

    try files.remove(listing.records[0], readIn: listing)
    try files.discard(listing)

    #expect(try listed() == ["broken.json", name("s-1")].sorted(), "what was not judged stays")
  }

  @Test func test_aFileAsItWasRead_isRemoved() throws {
    try files.write(record("s-1"))
    let listing = try files.listing()

    try files.remove(listing.records[0], readIn: listing)

    #expect(try listed().isEmpty, "gone")
  }

  @Test func test_noFolder_isAnEmptyList() throws {
    #expect(try files.listing() == SessionListing(records: [], unusable: []), "nothing yet")
  }
}
