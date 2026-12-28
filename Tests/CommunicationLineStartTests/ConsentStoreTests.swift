import CommunicationLineDomain
import CommunicationLineStart
import Darwin
import Foundation
import Testing

/// Which agents a person switched on, and under which number.
final class ConsentStoreTests {
  private let store: URL

  init() throws {
    store = URL(
      fileURLWithPath: "/tmp/clf-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: false)
  }

  deinit { try? FileManager.default.removeItem(at: store) }

  private var path: String { store.path + "/start/consent.json" }
  private var consents: ConsentStore { ConsentStore(storeFolder: store) }
  private let a = PrincipalID("a")
  private let b = PrincipalID("b")

  @Test func test_withoutAFile_nobodyIsSwitchedOn() throws {
    #expect(try consents.entries().isEmpty, "nothing")
    #expect(try consents.entry(of: a) == nil, "nobody")
    #expect(!FileManager.default.fileExists(atPath: store.path + "/start"), "reading creates none")
  }

  @Test func test_anEntry_isKeptWithItsRights_inAPrivateFile() throws {
    let added = try consents.add(a, madeRules: ["principal:x"])

    #expect(added == Consent(agent: a, number: 1, madeRules: ["principal:x"]), "the first")
    #expect(try consents.entry(of: a) == added, "read back")
    var status = stat()
    #expect(lstat(path, &status) == 0 && status.st_mode & 0o777 == 0o600, "private")
  }

  @Test func test_aNumber_isNeverUsedTwice() throws {
    #expect(try consents.add(a, madeRules: []).number == 1, "first")
    #expect(try consents.add(b, madeRules: []).number == 2, "second")
    try consents.remove(b)
    try consents.remove(a)

    #expect(try consents.entries().isEmpty, "all gone")
    #expect(try consents.add(a, madeRules: []).number == 3, "after removal, a new one")
  }

  @Test func test_switchingOnAgain_replacesTheEntry_andKeepsTheRightsItMadeBefore() throws {
    _ = try consents.add(a, madeRules: ["family:f"])
    let again = try consents.add(a, madeRules: ["principal:x"])

    #expect(again.number == 2, "a new consent")
    #expect(again.madeRules == ["family:f", "principal:x"], "both are still ours to take back")
    #expect(try consents.entries() == [again], "one entry an agent")
  }

  @Test func test_removing_givesBackWhatWasThere() throws {
    let added = try consents.add(a, madeRules: [])

    #expect(try consents.remove(a) == added, "what it was")
    #expect(try consents.remove(a) == nil, "a second time there is nothing")
  }

  @Test func test_twoWritersAtOnce_loseNothing() async throws {
    let store = self.store
    try await withThrowingTaskGroup(of: Void.self) { group in
      for index in 1...24 {
        group.addTask {
          _ = try ConsentStore(storeFolder: store).add(PrincipalID("p\(index)"), madeRules: [])
        }
      }
      try await group.waitForAll()
    }

    let entries = try consents.entries()
    #expect(entries.count == 24, "every entry is there")
    #expect(Set(entries.map(\.number)).count == 24, "and every number is its own")
  }

  @Test func test_aFileThatOthersCanRead_orThatIsBroken_isAnError() throws {
    _ = try consents.add(a, madeRules: [])
    chmod(path, 0o644)
    #expect(throws: StartFileError.self, "others can read it") { try consents.entries() }

    chmod(path, 0o600)
    try Data("{}".utf8).write(to: URL(fileURLWithPath: path))
    chmod(path, 0o600)
    #expect(throws: (any Error).self, "broken is not empty") { try consents.entries() }
    #expect(throws: (any Error).self, "and nothing is written over it") {
      _ = try consents.add(b, madeRules: [])
    }
  }
}
