import CommunicationLineSetup
import Foundation
import Testing

private struct Tracked: TrackingProbe {
  let tracked: Bool
  func state(of path: String) -> TrackingState { tracked ? .tracked : .free }
}

private struct OfAnother: AccessProbe {
  func access(of path: String) -> PathAccess? { .init(isOwn: false, isWritableByOthers: false) }
  func untrustedFolder(above path: String) -> String? { nil }
  func canWrite(_ path: String) -> Bool { true }
}

struct LinkTargetTests {
  private func target(
    _ fixture: SetupFixture, tracked: Bool = false, access: any AccessProbe = DiskAccessProbe()
  ) -> LinkTarget {
    LinkTarget(home: fixture.home, access: access, tracking: Tracked(tracked: tracked))
  }

  private func refusal(_ target: LinkTarget, _ path: URL) -> LinkTarget.Refusal.Code? {
    do {
      _ = try target.read(path.path)
      return nil
    } catch {
      return (error as? LinkTarget.Refusal)?.code
    }
  }

  @Test func test_aPlainFileOfTheCaller_isRead() throws {
    let fixture = try SetupFixture()
    let file = fixture.home.appendingPathComponent("work/CLAUDE.local.md")
    try fixture.write("notes\n", to: file, mode: 0o644)

    let read = try target(fixture).read(file.path)

    #expect(read == Data("notes\n".utf8), "its bytes")
    #expect(
      try target(fixture).read(file.deletingLastPathComponent().path + "/new.md") == nil,
      "a file that is not there yet")
  }

  @Test(arguments: [
    ("linkedFile", "target_linked"), ("linkedFolder", "target_linked"),
    ("folder", "target_not_a_file"), ("noFolder", "target_folder_missing"),
    ("groupWritable", "target_writable"), ("tooLarge", "target_too_large"),
    ("notText", "target_not_text"), ("mixed", "target_line_endings"),
    ("hardLink", "target_linked"), ("folderOthersWrite", "target_folder_writable"),
    ("folderGroupWrites", "target_folder_writable"),
  ])
  func test_whatIsNotToBeWritten_isRefused(case name: String, code: String) throws {
    let fixture = try SetupFixture()
    let folder = fixture.home.appendingPathComponent("work")
    var file = folder.appendingPathComponent("CLAUDE.local.md")
    try fixture.write("notes\n", to: file)
    let manager = FileManager.default
    switch name {
    case "linkedFile":
      file = folder.appendingPathComponent("link.md")
      try manager.createSymbolicLink(
        at: file, withDestinationURL: folder.appendingPathComponent("CLAUDE.local.md"))
    case "linkedFolder":
      let link = fixture.home.appendingPathComponent("linked")
      try manager.createSymbolicLink(at: link, withDestinationURL: folder)
      file = link.appendingPathComponent("CLAUDE.local.md")
    case "folder": file = folder
    case "noFolder": file = folder.appendingPathComponent("none/CLAUDE.local.md")
    case "groupWritable":
      try manager.setAttributes([.posixPermissions: 0o620], ofItemAtPath: file.path)
    case "hardLink":
      try manager.linkItem(at: file, to: folder.appendingPathComponent("second-name.md"))
    case "folderOthersWrite":
      try manager.setAttributes([.posixPermissions: 0o757], ofItemAtPath: folder.path)
    case "folderGroupWrites":
      try manager.setAttributes([.posixPermissions: 0o775], ofItemAtPath: folder.path)
    case "tooLarge": try Data(count: (1 << 20) + 1).write(to: file)
    case "notText": try Data([0xFF, 0xFE, 0x00]).write(to: file)
    default: try fixture.write("one\r\ntwo\n", to: file)
    }

    #expect(refusal(target(fixture), file)?.rawValue == code, "nothing is written there")
  }

  @Test func test_aFileOfAnotherOwner_orOneGitTracks_isRefused() throws {
    let fixture = try SetupFixture()
    let file = fixture.home.appendingPathComponent("CLAUDE.md")
    try fixture.write("notes\n", to: file)

    #expect(refusal(target(fixture, access: OfAnother()), file) == .notYours, "not the caller's")
    #expect(refusal(target(fixture, tracked: true), file) == .tracked, "it would be published")
  }
}

extension LinkTargetTests {
  @Test func test_aFolderOfAnotherAccountOnTheWay_isRefused() throws {
    let fixture = try SetupFixture()
    let file = fixture.home.appendingPathComponent("work/CLAUDE.local.md")
    try fixture.write("notes\n", to: file)
    struct Strangers: AccessProbe {
      func access(of path: String) -> PathAccess? { DiskAccessProbe().access(of: path) }
      func untrustedFolder(above path: String) -> String? { "/some/folder" }
      func canWrite(_ path: String) -> Bool { true }
    }

    #expect(
      refusal(target(fixture, access: Strangers()), file)?.rawValue == "target_folder_writable",
      "what the probe names as replaceable by others stops the run")
  }
}

extension LinkTargetTests {
  /// A real repository: an untracked file that is not ignored would go into the next commit.
  @Test func test_inAWorkTree_onlyAnIgnoredFileIsWritten() throws {
    let fixture = try SetupFixture()
    let folder = fixture.home.appendingPathComponent("repo")
    let file = folder.appendingPathComponent("docs/CLAUDE.local.md")
    try fixture.write("notes\n", to: file)
    #expect(
      QuietPrograms().status(of: "/usr/bin/git", ["-C", folder.path, "init", "-q"]) == 0,
      "a repository")
    let target = LinkTarget(home: fixture.home)

    #expect(refusal(target, file)?.rawValue == "target_not_ignored", "the next add takes it")

    try fixture.write(
      "/docs/CLAUDE.local.md\n", to: folder.appendingPathComponent(".git/info/exclude"))
    #expect(refusal(target, file) == nil, "a file git ignores stays on this Mac")
  }
}

extension LinkTargetTests {
  /// The temporary folder of the system lies behind `/var`, itself a link to `/private/var`.
  private func outside() throws
    -> (fixture: SetupFixture, other: SetupFixture, folder: URL, spellings: [String])
  {
    let fixture = try SetupFixture()
    let other = try SetupFixture()
    let folder = other.home.appendingPathComponent("repo")
    try other.write("notes\n", to: folder.appendingPathComponent("CLAUDE.local.md"))
    let path = folder.path
    let short = path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
    try #require(short.hasPrefix("/var/"), "the temporary folder is behind /var: \(path)")
    return (fixture, other, folder, [short, "/private" + short])
  }

  @Test func test_aPathThroughASystemLink_isReadInEitherSpelling() throws {
    let (fixture, other, _, spellings) = try outside()
    defer { withExtendedLifetime(other) {} }

    for spelling in spellings {
      let read = try target(fixture).read(spelling + "/CLAUDE.local.md")
      #expect(read == Data("notes\n".utf8), "the same real file: \(spelling)")
    }
  }

  @Test func test_aLinkedFolderOnTheWay_isRefusedInEitherSpelling() throws {
    let (fixture, other, folder, spellings) = try outside()
    defer { withExtendedLifetime(other) {} }
    try other.write("notes\n", to: folder.appendingPathComponent("docs/CLAUDE.local.md"))
    let link = folder.deletingLastPathComponent().appendingPathComponent("linked")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)

    for spelling in spellings {
      let path = (spelling as NSString).deletingLastPathComponent + "/linked/docs/CLAUDE.local.md"
      var code: LinkTarget.Refusal.Code?
      do { _ = try target(fixture).read(path) } catch {
        code = (error as? LinkTarget.Refusal)?.code
      }
      #expect(code == .linked, "a real link stays refused: \(spelling)")
    }
  }
}

extension LinkTargetTests {
  @Test func test_aPathThatIsNotAbsolute_isRefused() throws {
    let fixture = try SetupFixture()

    // A folder that is there under the working directory of the tests.
    let refused = #expect(throws: LinkTarget.Refusal.self) {
      _ = try LinkTarget(home: fixture.home, tracking: Tracked(tracked: false))
        .read("Sources/CLAUDE.local.md")
    }

    #expect(refused?.code == .notAFile, "\(String(describing: refused))")
  }
}
