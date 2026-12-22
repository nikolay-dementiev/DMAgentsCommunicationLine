import CommunicationLineInstall
import Foundation
import Testing

/// Stands for the icon drawing, `iconutil` and `codesign`: it leaves the files they would leave.
private final class FakeTools: CommandRunning, @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [[String]] = []
  /// The tool that answers with a failure.
  var failing: String?
  var calls: [[String]] { lock.withLock { recorded } }

  func run(_ executable: String, _ arguments: [String]) throws -> CommandResult {
    lock.withLock { recorded.append([executable] + arguments) }
    let tool = URL(fileURLWithPath: executable).lastPathComponent
    if tool == failing { return CommandResult(status: 1, output: "no") }
    switch tool {
    case "commline-notifier":
      try FileManager.default.createDirectory(
        atPath: arguments[1], withIntermediateDirectories: true)
      try Data("png".utf8).write(to: URL(fileURLWithPath: arguments[1] + "/icon_16x16.png"))
    case "iconutil":
      try Data("icns".utf8).write(to: URL(fileURLWithPath: arguments[3]))
    default:
      let signature = URL(fileURLWithPath: arguments.last ?? "")
        .appendingPathComponent("Contents/_CodeSignature", isDirectory: true)
      try FileManager.default.createDirectory(at: signature, withIntermediateDirectories: true)
      try Data("sealed".utf8).write(to: signature.appendingPathComponent("CodeResources"))
    }
    return CommandResult(status: 0, output: "")
  }
}

private struct Rig {
  let tools = FakeTools()
  let world: MailWorld
  var folder: URL { world.folder.appendingPathComponent("notifier", isDirectory: true) }
  var app: URL { folder.appendingPathComponent("commline.app", isDirectory: true) }

  init() throws {
    world = try MailWorld(tools: tools)
    try ship("program 1")
  }

  func ship(_ text: String) throws {
    try Data(text.utf8).write(
      to: world.executables.url.appendingPathComponent("commline-notifier"))
  }

  func text(_ path: String) throws -> String {
    String(decoding: try Data(contentsOf: app.appendingPathComponent(path)), as: UTF8.self)
  }

  func entries() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
  }
}

struct NotifierBundleTests {
  @Test func test_installAssemblesTheSignedBundle_andListsItsFiles() throws {
    let rig = try Rig()

    let report = try rig.world.installer.installMailPrograms()

    #expect(report.notifier == .installed(rig.app.path), "said where it is")
    #expect(try rig.text("Contents/MacOS/commline-notifier") == "program 1", "the program")
    #expect(try rig.text("Contents/Resources/commline.icns") == "icns", "the icon")
    let info = try #require(
      try PropertyListSerialization.propertyList(
        from: Data(contentsOf: rig.app.appendingPathComponent("Contents/Info.plist")),
        format: nil) as? [String: Any], "a property list")
    #expect(info["CFBundleIdentifier"] as? String == "com.commline.notifier", "the id")
    #expect(info["CFBundleExecutable"] as? String == "commline-notifier", "what runs")
    #expect(info["LSUIElement"] as? Bool == true, "no icon in the Dock")
    let sign = try #require(rig.tools.calls.last, "a tool ran")
    #expect(
      sign.dropLast() == [
        "/usr/bin/codesign", "--force", "--sign", "-", "--identifier", "com.commline.notifier",
      ], "signed for this Mac only")
    #expect(try rig.entries() == ["commline.app"], "nothing half made is left")
    let manifest = String(decoding: try Data(contentsOf: rig.world.manifest), as: UTF8.self)
    #expect(manifest.contains("Contents/_CodeSignature/CodeResources"), "every file is listed")
  }

  @Test func test_anUpgradeReplacesTheBundle() throws {
    let rig = try Rig()
    _ = try rig.world.installer.installMailPrograms()
    try rig.ship("program 2")

    let report = try rig.world.installer.installMailPrograms()

    #expect(report.notifier == .installed(rig.app.path), "replaced")
    #expect(try rig.text("Contents/MacOS/commline-notifier") == "program 2", "the new one")
    #expect(try rig.entries() == ["commline.app"], "the old one is gone")
  }

  @Test func test_aBundleNobodyListed_orChanged_isLeftAsItIs() throws {
    let foreign = try Rig()
    try foreign.world.write("theirs", to: foreign.app.appendingPathComponent("Contents/x"))
    let changed = try Rig()
    _ = try changed.world.installer.installMailPrograms()
    try changed.world.write(
      "edited", to: changed.app.appendingPathComponent("Contents/Info.plist"))

    for rig in [foreign, changed] {
      let report = try rig.world.installer.installMailPrograms()

      guard case .notInstalled(let reason) = report.notifier else {
        Issue.record("it was replaced: \(report.notifier)")
        continue
      }
      #expect(reason.contains(rig.app.path), "names it: \(reason)")
    }
    #expect(try foreign.text("Contents/x") == "theirs", "untouched")
    #expect(try changed.text("Contents/Info.plist") == "edited", "untouched")
  }

  @Test func test_aToolThatFails_isSaid_andTheMailProgramsAreInstalled() throws {
    let rig = try Rig()
    rig.tools.failing = "codesign"

    let report = try rig.world.installer.installMailPrograms()

    guard case .notInstalled(let reason) = report.notifier else {
      Issue.record("said installed")
      return
    }
    #expect(reason.contains("codesign"), "names the tool: \(reason)")
    let hook = rig.world.bin.appendingPathComponent("mail-hook")
    #expect(FileManager.default.fileExists(atPath: hook.path), "the rest is there")
    #expect(!FileManager.default.fileExists(atPath: rig.app.path), "no unsigned bundle")
  }

  @Test func test_uninstallLeavesCopiesNoInstallPlaced_andNeverFollowsALink() throws {
    let kept = try Rig()
    _ = try kept.world.installer.installMailPrograms()
    let other = kept.world.home.url.appendingPathComponent("other.app", isDirectory: true)
    let theirs = other.appendingPathComponent("Contents/Info.plist")
    try kept.world.write("theirs", to: theirs)
    try FileManager.default.createSymbolicLink(
      at: kept.folder.appendingPathComponent("commline.app.old"), withDestinationURL: other)
    try kept.world.write("x", to: kept.app.appendingPathComponent("Contents/extra"))
    let bare = try Rig()
    try FileManager.default.removeItem(
      at: bare.world.executables.url.appendingPathComponent("commline-notifier"))
    _ = try bare.world.installer.installMailPrograms()
    let copy = bare.folder.appendingPathComponent("commline.app.old/Contents/Info.plist")
    try bare.world.write("mine", to: copy)

    let report = try kept.world.uninstaller.uninstall(deleteData: false)
    let bareReport = try bare.world.uninstaller.uninstall(deleteData: false)

    #expect(try Data(contentsOf: theirs) == Data("theirs".utf8), "nothing behind a link goes")
    #expect(
      report.left.contains { $0.hasSuffix("/commline.app.old") },
      "the link is named: \(report.left)")
    #expect(
      report.left.contains { $0.hasSuffix("/Contents/extra") }, "so is an added file")
    #expect(try Data(contentsOf: copy) == Data("mine".utf8), "no install placed this copy")
    #expect(
      bareReport.left.contains { $0.hasSuffix("/commline.app.old") }, "named: \(bareReport.left)")
  }

  @Test func test_installKeepsAFileItDidNotDrawInTheIconsetFolder() throws {
    let rig = try Rig()
    _ = try rig.world.installer.installMailPrograms()
    let theirs = rig.folder.appendingPathComponent("commline.iconset/notes.txt")
    try rig.world.write("mine", to: theirs)

    let report = try rig.world.installer.installMailPrograms()

    #expect(try Data(contentsOf: theirs) == Data("mine".utf8), "the file stays")
    guard case .notInstalled(let reason) = report.notifier else {
      Issue.record("said installed: \(report.notifier)")
      return
    }
    #expect(reason.contains("commline.iconset"), "names the folder: \(reason)")
  }

  @Test func test_uninstallRemovesAHalfDrawnIconsetOfItsOwn() throws {
    let rig = try Rig()
    rig.tools.failing = "iconutil"
    _ = try rig.world.installer.installMailPrograms()

    let report = try rig.world.uninstaller.uninstall(deleteData: false)

    #expect(!FileManager.default.fileExists(atPath: rig.folder.path), "nothing stays")
    #expect(report.left.isEmpty, "nothing to name: \(report.left)")
  }

  @Test func test_uninstallRemovesTheBundleAndItsOwnFiles_andKeepsWhatItDoesNotKnow() throws {
    let rig = try Rig()
    _ = try rig.world.installer.installMailPrograms()
    let exchange = rig.folder.appendingPathComponent("exchange", isDirectory: true)
    let id = UUID().uuidString
    let ours = [
      "\(id).request.json", "\(id).result.json", "\(id).request.json.claimed", ".\(id).new",
      "settings.json", "window.json",
    ]
    // The endings are those of the exchange; the names are not.
    let theirs = ["notes.new", "note.txt", "plan.request.json", "tax.result.json", "x.claimed"]
    for name in ours + theirs {
      try rig.world.write("x", to: exchange.appendingPathComponent(name))
    }

    let report = try rig.world.uninstaller.uninstall(deleteData: false)

    #expect(!FileManager.default.fileExists(atPath: rig.app.path), "the bundle is gone")
    let left = try FileManager.default.contentsOfDirectory(atPath: exchange.path)
    #expect(left.sorted() == theirs.sorted(), "only files this product did not write stay")
    #expect(
      report.left == theirs.sorted().map { exchange.appendingPathComponent($0).path },
      "and are named: \(report.left)")
  }
}
