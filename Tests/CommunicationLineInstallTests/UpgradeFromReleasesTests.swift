import CommunicationLineInstall
import Foundation
import SQLite3
import Testing

/// This version installed over what two released versions and a development build left. The home folder
/// and the programs are temporary and launchd is a recording stand-in: nothing here touches a real
/// account.
struct UpgradeFromReleasesTests {
  /// What 0.2.0 left: the service, the client and the commline manifest, no mail program and no mail
  /// manifest, and a store with an owner token and mail in it.
  private func homeOfRelease020() throws -> (world: MailWorld, ownerToken: String) {
    let world = try MailWorld()
    _ = try world.installer.install()
    let layout = HostLayout(home: world.home.url)
    // The real store of 0.2.0 (see the note beside the fixture), not a stand-in file.
    let fixture = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Fixtures/upgrade/schema-10")
    for url in try FileManager.default.contentsOfDirectory(
      at: layout.storeFolder, includingPropertiesForKeys: nil)
    where url.lastPathComponent.hasPrefix("commline.sqlite")
      || url.lastPathComponent == "owner.token"
    {
      try FileManager.default.removeItem(at: url)
    }
    try FileManager.default.copyItem(
      at: fixture.appendingPathComponent("store/commline.sqlite"), to: layout.databaseURL)
    try FileManager.default.copyItem(
      at: fixture.appendingPathComponent("tokens/owner.token"), to: layout.ownerTokenURL)
    for url in [layout.databaseURL, layout.ownerTokenURL] {
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    try FileManager.default.removeItem(at: world.folder)
    return (world, try String(contentsOf: layout.ownerTokenURL, encoding: .utf8))
  }

  @Test func test_install_over0_2_0_placesTheMailProgramsAndKeepsTheStore() throws {
    let (world, ownerToken) = try homeOfRelease020()

    let report = try world.installer.install()

    #expect(report.mail?.upgraded == false, "the mail programs are new, not an upgrade")
    for name in MailWorld.names {
      #expect(
        FileManager.default.fileExists(atPath: world.bin.appendingPathComponent(name).path),
        "\(name) is placed")
    }
    #expect(FileManager.default.fileExists(atPath: world.manifest.path), "the mail manifest")
    let layout = HostLayout(home: world.home.url)
    #expect(
      try String(contentsOf: layout.ownerTokenURL, encoding: .utf8) == ownerToken,
      "the owner token is as 0.2.0 left it")
    #expect(try Self.count("principals", in: layout.databaseURL) == 4, "the four principals")
    #expect(try Self.count("messages", in: layout.databaseURL) == 5, "the five messages")
  }

  @Test func test_install_leavesAFileOfThePersonWithTheNameOfAStagingFile() throws {
    let world = try MailWorld()
    try FileManager.default.createDirectory(
      at: world.bin, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let mine = world.bin.appendingPathComponent(".mail-hook.new")
    try Data("kept".utf8).write(to: mine)

    _ = try world.installer.install()

    #expect(
      (try? String(contentsOf: mine, encoding: .utf8)) == "kept",
      "a file that the install did not create is not removed or replaced")
    #expect(
      FileManager.default.fileExists(atPath: world.bin.appendingPathComponent("mail-hook").path),
      "and the program is still placed")
  }

  private static func count(_ table: String, in database: URL) throws -> Int {
    var handle: OpaquePointer?
    guard sqlite3_open_v2(database.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
      throw CocoaError(.fileReadUnknown)
    }
    defer { sqlite3_close(handle) }
    var statement: OpaquePointer?
    guard
      sqlite3_prepare_v2(handle, "SELECT count(*) FROM \(table)", -1, &statement, nil) == SQLITE_OK
    else { throw CocoaError(.fileReadUnknown) }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else { throw CocoaError(.fileReadUnknown) }
    return Int(sqlite3_column_int64(statement, 0))
  }

  @Test func test_uninstall_afterTheUpgradeFrom0_2_0_removesTheMailProgramsAndTheService() throws {
    let (world, _) = try homeOfRelease020()
    _ = try world.installer.install()

    let report = try Uninstaller(
      layout: HostLayout(home: world.home.url), userID: 501, launchd: world.launchd,
      pendingMail: StorePendingMailCounter()
    ).uninstall(deleteData: false)

    #expect(
      !FileManager.default.fileExists(atPath: world.bin.appendingPathComponent("mail-hook").path),
      "the mail programs are gone")
    #expect(!report.removed.isEmpty, "the report lists what it removed")
    #expect(
      FileManager.default.fileExists(atPath: HostLayout(home: world.home.url).databaseURL.path),
      "the data stays")
  }

  @Test func test_install_overADevelopmentInstallWithoutMailWake_addsItAndChangesTheVersion() throws
  {
    let world = try MailWorld()
    _ = try world.installer.install()
    // A development build that had six programs: no `mail-wake` in the folder or the manifest.
    try FileManager.default.removeItem(at: world.bin.appendingPathComponent("mail-wake"))
    let listed = try JSONSerialization.jsonObject(with: Data(contentsOf: world.manifest))
    var document = try #require(listed as? [String: Any])
    let programs = try #require(document["programs"] as? [[String: String]])
    document["programs"] = programs.filter { $0["name"] != "mail-wake" }
    document["product_version"] = "0.3.0-development"
    try JSONSerialization.data(withJSONObject: document).write(to: world.manifest)

    let report = try world.installer.install()

    #expect(report.mail?.upgraded == true, "the earlier manifest makes it an upgrade")
    #expect(
      FileManager.default.fileExists(atPath: world.bin.appendingPathComponent("mail-wake").path),
      "mail-wake is placed")
    let after = try JSONSerialization.jsonObject(with: Data(contentsOf: world.manifest))
    let names = (after as? [String: Any])?["programs"] as? [[String: String]]
    #expect(
      Set((names ?? []).compactMap { $0["name"] }) == Set(MailWorld.names),
      "the manifest lists all seven")
    #expect(
      (after as? [String: Any])?["product_version"] as? String != "0.3.0-development",
      "the manifest carries the version of this install")
  }
}

struct StagedFileTests {
  @Test func test_aWriteThatCannotReplaceItsTarget_leavesNoStagedFileBehind() throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("staged-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: folder) }
    // A folder where the file goes: the staged file is written, and the rename over it fails.
    let target = folder.appendingPathComponent("mail-hook")
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)

    #expect(throws: (any Error).self, "a folder cannot be replaced by a file") {
      try HostMailFiles().write(Data("program".utf8), to: target, mode: 0o755)
    }

    let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    #expect(left == ["mail-hook"], "only the target is there, no staged copy: \(left)")
  }
}
