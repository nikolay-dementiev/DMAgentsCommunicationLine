import AgentMailAdapters
import AgentMailTestSupport
import Foundation
import Testing

/// A file is only as safe as the folders above it: who can write one of them can replace it.
@Suite struct FileTrustParentsTests {
  private static let administrators: gid_t = 80
  private let folder = TemporaryFolder()

  private func set(_ mode: Int, _ path: String) throws {
    try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
  }

  /// `outer/inner/item`, all private; returns the path of the item.
  private func nested() throws -> String {
    let item = folder.write("outer/inner/item", "x", mode: 0o700)
    try set(0o700, folder.file("outer"))
    try set(0o700, folder.file("outer/inner"))
    return item
  }

  private func refusal(_ path: String, follow: Bool = false) -> String? {
    do {
      try FileTrust.check(
        path: path, kind: .regularFile, label: "file", callerID: getuid(), follow: follow)
      return nil
    } catch {
      return "\(error)"
    }
  }

  @Test(arguments: ["outer/inner", "outer"])
  func aParentThatOthersCanWriteIsRefusedAndNamed(parent: String) throws {
    let item = try nested()
    #expect(refusal(item) == nil, "private folders are trusted")
    try set(0o707, folder.file(parent))
    let reason = refusal(item)
    #expect(reason?.contains("/\(parent) ") == true, "the folder is named: \(reason ?? "trusted")")
  }

  @Test func aStickyFolderLetsNobodyReplaceTheEntriesOfOthers() throws {
    let item = try nested()
    try #require(chmod(folder.file("outer"), 0o1777) == 0, "sticky")
    #expect(refusal(item) == nil, "as in /tmp")
  }

  /// Members of the administrators' group can become root, so their write access adds nothing.
  @Test(.enabled(if: FileTrustParentsTests.callerIsAdministrator))
  func aFolderTheAdministratorsCanWriteIsTrusted() throws {
    let item = try nested()
    let outer = folder.file("outer")
    try #require(chown(outer, getuid(), Self.administrators) == 0, "group admin")
    try #require(chmod(outer, 0o775) == 0, "group writable")
    #expect(refusal(item) == nil, "as /Applications and similar folders")
  }

  @Test func aLinkInThePathIsFollowedToFoldersThatAreChecked() throws {
    let item = try nested()
    try FileManager.default.createSymbolicLink(
      atPath: folder.file("alias"), withDestinationPath: folder.file("outer"))
    #expect(refusal(folder.file("alias/inner/item")) == nil, "a link of the caller to safe folders")
    try set(0o707, folder.file("outer"))
    #expect(refusal(folder.file("alias/inner/item")) != nil, "the target of the link counts")
    #expect(FileManager.default.fileExists(atPath: item), "nothing was changed")
  }

  @Test func theFoldersBehindAFollowedLinkAreChecked() throws {
    let item = try nested()
    let link = folder.file("program")
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: item)
    #expect(refusal(link, follow: true) == nil, "a program installed behind a link")
    try set(0o707, folder.file("outer/inner"))
    #expect(refusal(link, follow: true) != nil, "its folder is open to others")
  }

  private static var callerIsAdministrator: Bool {
    var groups = [gid_t](repeating: 0, count: 64)
    let count = getgroups(Int32(groups.count), &groups)
    return count > 0 && groups.prefix(Int(count)).contains(administrators)
  }
}
