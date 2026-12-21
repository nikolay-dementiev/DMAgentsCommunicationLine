import AgentMailAdapters
import AgentMailShared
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

  /// `safe/program -> open/hop -> <system program>`: neither end of the chain names `open`.
  @Test func aLinkInTheMiddleOfAChainIsUnderItsFoldersRulesToo() throws {
    for name in ["safe", "open"] {
      try FileManager.default.createDirectory(
        atPath: folder.file(name), withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700])
    }
    let program = folder.write("safe/bin", "x", mode: 0o700)
    try FileManager.default.createSymbolicLink(
      atPath: folder.file("open/hop"), withDestinationPath: program)
    try FileManager.default.createSymbolicLink(
      atPath: folder.file("safe/program"), withDestinationPath: "../open/hop")
    #expect(refusal(folder.file("safe/program"), follow: true) == nil, "private folders")

    try set(0o707, folder.file("open"))
    let reason = refusal(folder.file("safe/program"), follow: true)

    #expect(reason?.contains("/open ") == true, "the folder of the hop: \(reason ?? "trusted")")
  }

  /// In a sticky folder the owner of a link can still replace it, so the owner of the link counts.
  @Test func aLinkOfSomebodyElseInASharedFolderIsRefused() throws {
    let link = "/tmp/file-trust-\(UUID().uuidString)"
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/usr/bin/true")
    defer { unlink(link) }

    let reason = #expect(throws: FileTrust.Refusal.self, "not the caller's link") {
      try FileTrust.check(
        path: link, kind: .regularFile, label: "program", callerID: getuid() + 1, follow: true,
        rootMayOwn: true)
    }

    #expect(reason?.description.contains(link) == true, "the link: \(reason?.description ?? "-")")
  }

  @Test func aStateFolderStillToBeMadeUnderAFolderOthersCanWriteIsRefused() throws {
    _ = try nested()
    let state = folder.file("outer/inner/missing/state")
    #expect(AgentStackLoader.refusal(ofStateFolder: state) == nil, "made later, private")

    try set(0o707, folder.file("outer"))
    let reason = AgentStackLoader.refusal(ofStateFolder: state)

    #expect(reason?.contains("/outer ") == true, "the folder is named: \(reason ?? "trusted")")
  }

  /// With a slash after it the system looks through the link, and the walk would not see that.
  @Test func aLinkedStateFolderNamedWithASlashIsStillALink() throws {
    _ = try nested()
    try FileManager.default.createSymbolicLink(
      atPath: folder.file("state"), withDestinationPath: folder.file("outer/inner"))

    for path in [folder.file("state"), folder.file("state") + "/", folder.file("state") + "//"] {
      #expect(AgentStackLoader.refusal(ofStateFolder: path) != nil, "refused: \(path)")
    }
  }

  /// What a umask of 002 leaves: only the administrators' group may write a folder above.
  @Test func aParentThatAnOrdinaryGroupCanWriteIsRefused() throws {
    let item = try nested()
    try #require(getgid() != Self.administrators, "the test runs in an ordinary group")
    try #require(chown(folder.file("outer"), getuid(), getgid()) == 0, "our own group")
    try set(0o770, folder.file("outer"))

    let reason = refusal(item)

    #expect(reason?.contains("/outer which others can write") == true, "\(reason ?? "trusted")")
  }

  /// The item belongs to root, so only the folders on the way to it can be somebody else's: the
  /// caller id stands in for another user, to whom the folders of this one are foreign.
  @Test func aParentThatSomebodyElseOwnsIsRefused() throws {
    let link = folder.file("program")
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/usr/bin/true")

    let refused = #expect(throws: FileTrust.Refusal.self, "not the caller's folders") {
      try FileTrust.check(
        path: link, kind: .regularFile, label: "program", callerID: getuid() + 1, follow: true,
        rootMayOwn: true)
    }

    let reason = refused?.description ?? ""
    let named = try #require(
      reason.components(separatedBy: " is under ").last?
        .components(separatedBy: " which another user owns").first, "\(reason)")
    var info = stat()
    #expect(lstat(named, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR, "a folder: \(reason)")
  }
}
