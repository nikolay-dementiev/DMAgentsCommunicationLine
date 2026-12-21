import AgentMailKit
import AgentMailTestSupport
import Foundation
import Testing

/// `mail-settings init` makes the master file of a new person, and never touches one that is there.
@Suite struct InitToolTests {
  private let folder = TemporaryFolder()
  private var settings: String { folder.file("config/agent-mail") }
  private var master: String { "\(settings)/agents_settings.json" }

  private func run(_ extra: [String] = []) async -> KitResult {
    await KitMain.execute(
      tool: .settings, arguments: ["init", "--settings-dir", settings] + extra, environment: [:])
  }

  private func mode(_ path: String) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: path)
    return (attributes[.posixPermissions] as? Int) ?? -1
  }

  private func plant(_ text: String) throws {
    try FileManager.default.createDirectory(
      atPath: settings, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try Data(text.utf8).write(to: URL(fileURLWithPath: master))
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: master)
  }

  private var onDisk: String { (try? String(contentsOfFile: master, encoding: .utf8)) ?? "" }

  @Test func aNewPersonGetsAnEmptyMasterInAPrivateFolder() async throws {
    let result = await run()

    #expect(result.status == 0, "done: \(result.stderr)")
    let file = try MasterFile.parse(Data(onDisk.utf8))
    #expect(file.agents.isEmpty && file.families.isEmpty, "nothing is made up: \(onDisk)")
    #expect(try mode(master) == 0o600, "the file is private")
    #expect(try mode(settings) == 0o700, "and so is its folder")
    #expect(result.stdout.contains("wrote \(master)"), "what was written: \(result.stdout)")
    #expect(result.stdout.contains("mail-settings add-agent"), "the next command: \(result.stdout)")
    let left = try FileManager.default.contentsOfDirectory(atPath: settings).sorted()
    #expect(left.contains("agents_settings.json"), "the master: \(left)")
    #expect(!left.contains { $0.hasSuffix(".tmp") }, "no temporary file stays: \(left)")
  }

  @Test func aMasterThatIsThereIsLeftAsItIs() async throws {
    let text = #"{"version":1,"families":{"fam":{}},"agents":{},"mine":true}"#
    try plant(text)

    let result = await run(["--json"])

    #expect(result.status == 0, "nothing to do: \(result.stderr)")
    #expect(result.stdout.contains(#""result":"exists""#), "it says so: \(result.stdout)")
    #expect(onDisk == text, "not one byte changed")
  }

  @Test(arguments: ["{", #"{"version":2,"families":{},"agents":{}}"#])
  func aFileThatIsNotAMasterIsRefusedAndKept(_ text: String) async throws {
    try plant(text)

    let result = await run(["--json"])

    #expect(result.status == 3, "refused: \(result.stdout)")
    #expect(result.stdout.contains(#""code":"master_invalid""#), "why: \(result.stdout)")
    #expect(onDisk == text, "the file is the person's to repair")
  }

  @Test func aLinkInPlaceOfTheMasterIsRefused() async throws {
    try plant("{}")
    try FileManager.default.removeItem(atPath: master)
    try FileManager.default.createSymbolicLink(
      atPath: master, withDestinationPath: folder.file("elsewhere.json"))

    let result = await run()

    #expect(result.status == 3, "refused: \(result.stdout) \(result.stderr)")
    #expect(
      !FileManager.default.fileExists(atPath: folder.file("elsewhere.json")),
      "nothing is written through the link")
  }

  @Test func aFolderOthersCanWriteIsRefused() async throws {
    try FileManager.default.createDirectory(atPath: settings, withIntermediateDirectories: true)
    #expect(chmod(settings, 0o777) == 0, "opened to everybody")

    let result = await run()

    #expect(result.status == 3, "refused: \(result.stdout)")
    #expect(result.stderr.contains("master_untrusted"), "why: \(result.stderr)")
    #expect(!FileManager.default.fileExists(atPath: master), "nothing written")
    #expect(try mode(settings) == 0o777, "its rights are not changed for the person")
  }

  @Test func argumentsAreRefused() async {
    let result = await run(["extra"])

    #expect(result.status == 2, "usage")
  }
}
