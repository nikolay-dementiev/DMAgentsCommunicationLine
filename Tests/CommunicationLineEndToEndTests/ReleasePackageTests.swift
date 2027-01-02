import Foundation
import Testing

/// The scripts that make the ready build of a release, run on the programs of this build.
struct ReleasePackageTests {
  private static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  private static let version = "0.0.0-test"
  private static let name = "commline-\(version)-macos"
  private static let expected = [
    "CommunicationLine_CommunicationLineStore.bundle", "LICENSE", "agent-mail", "commline",
    "commline-agent", "commline-notifier", "commline-service", "commline-starter", "mail-flip",
    "mail-hook", "mail-retire",
    "mail-settings", "mail-status", "mail-wake",
  ]

  private func run(_ program: String, _ arguments: [String]) throws -> (Int32, String) {
    let child = try Child(URL(fileURLWithPath: program), arguments)
    let status = try #require(child.waitForExit(), "\(program) did not end")
    return (status, child.standardOutput + child.standardError)
  }

  private func script(_ name: String, _ arguments: [String]) throws -> (Int32, String) {
    try run("/bin/bash", [Self.root.appendingPathComponent("scripts/\(name)").path] + arguments)
  }

  private var built: String {
    get throws { try builtExecutable("commline").deletingLastPathComponent().path }
  }

  @Test func test_thePackage_holdsTheProgramsSigned_withItsChecksum_andRuns() async throws {
    let kept = ShortFolder()
    let out = kept.url
    try await offPool {
      let made = try script("package-release.sh", [try built, out.path, Self.version])
      try #require(made.0 == 0, "packed: \(made.1)")
      let archive = out.appendingPathComponent("\(Self.name).tar.gz")
      let sum = try run("/usr/bin/shasum", ["-a", "256", archive.path])
      let listed = try String(
        contentsOf: out.appendingPathComponent("\(Self.name).tar.gz.sha256"), encoding: .utf8)
      #expect(listed == "\(sum.1.prefix(64))  \(Self.name).tar.gz\n", "the sum of the archive")

      let unpacked = ShortFolder()
      try FileManager.default.createDirectory(at: unpacked.url, withIntermediateDirectories: true)
      try #require(run("/usr/bin/tar", ["-xzf", archive.path, "-C", unpacked.path]).0 == 0)
      let folder = unpacked.url.appendingPathComponent(Self.name)
      let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
      #expect(names == Self.expected.sorted(), "exactly these: \(names)")
      let signed = try run(
        "/usr/bin/codesign",
        ["--verify", "--strict", folder.appendingPathComponent("commline").path])
      #expect(signed.0 == 0, "signed: \(signed.1)")
      let entry = try run(
        "/usr/bin/codesign",
        ["--display", "--verbose", folder.appendingPathComponent("commline-agent").path])
      #expect(entry.0 == 0, "the signature is shown: \(entry.1)")
      #expect(
        entry.1.contains("(adhoc,runtime)"),
        "hardened, as it runs outside a sandbox: \(entry.1)")

      let smoke = try script("smoke-release.sh", [archive.path])
      #expect(smoke.0 == 0, "a message goes through the unpacked programs: \(smoke.1)")
    }
    withExtendedLifetime(kept) {}
  }

  @Test func test_theReleasePage_saysWhatItIsNot_andHowToCheckIt() async throws {
    let made = try await offPool {
      try script("release-text.sh", ["1.2.3", "someone/tool", "Apple silicon only"])
    }

    #expect(made.0 == 0, "made: \(made.1)")
    #expect(made.1.contains("not notarised"), "says what it is not")
    #expect(made.1.contains("shasum -a 256 -c commline-1.2.3-macos.tar.gz.sha256"), "the sum")
    #expect(made.1.contains("--source-ref refs/tags/v1.2.3"), "bound to the tag")
    #expect(made.1.contains("release-notes-1.2.md"), "the notes of this line")
    #expect(!made.1.contains("xattr"), "never tells anybody to remove the quarantine mark")
    #expect(made.1.split(separator: "\n", omittingEmptySubsequences: false).count < 60, "short")
  }

  @Test(arguments: ["link", "home"])
  func test_whatMustNotLeaveTheMachine_isNotPacked(what: String) async throws {
    let keptBuild = ShortFolder()
    let kept = ShortFolder()
    let build = keptBuild.url
    let out = kept.url
    try await offPool {
      let files = FileManager.default
      let bundle = build.appendingPathComponent("CommunicationLine_CommunicationLineStore.bundle")
      try files.createDirectory(at: bundle, withIntermediateDirectories: true)
      for name in Self.expected where name != "LICENSE" && !name.hasSuffix(".bundle") {
        try files.copyItem(atPath: try built + "/" + name, toPath: build.path + "/" + name)
      }
      if what == "link" {
        try files.createSymbolicLink(
          atPath: bundle.path + "/elsewhere", withDestinationPath: "/etc/hosts")
      } else {
        // Put together here, so that no home folder stands in the sources.
        let foreign = ["", "Users", "somebody-else", "secret"].joined(separator: "/")
        try Data(foreign.utf8).write(to: bundle.appendingPathComponent("note"))
      }

      let made = try script("package-release.sh", [build.path, out.path, Self.version])

      #expect(made.0 != 0, "\(what) is refused: \(made.1)")
      #expect(!files.fileExists(atPath: out.path + "/\(Self.name).tar.gz"), "\(what): nothing")
    }
    withExtendedLifetime((keptBuild, kept)) {}
  }

  @Test func test_aBuildWithAProgramMissing_isNotPacked() async throws {
    let keptPartial = ShortFolder()
    let kept = ShortFolder()
    let partial = keptPartial.url
    let out = kept.url
    try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
    try await offPool {
      try FileManager.default.copyItem(
        atPath: try built + "/commline", toPath: partial.path + "/commline")

      let made = try script("package-release.sh", [partial.path, out.path, Self.version])

      #expect(made.0 != 0, "refused: \(made.1)")
      #expect(made.1.contains("commline-agent"), "names what is missing: \(made.1)")
      #expect(!FileManager.default.fileExists(atPath: out.path + "/\(Self.name).tar.gz"), "nothing")
    }
    withExtendedLifetime((keptPartial, kept)) {}
  }
}
