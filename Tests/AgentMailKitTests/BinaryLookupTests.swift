import Foundation
import Testing

/// The programs under test are the ones the running build made, wherever its scratch folder is:
/// a package folder that has no `.build` of its own must not make the harness lose them.
@Suite struct BinaryLookupTests {
  @Test func test_path_packageWithoutABuildFolder_findsTheProgramBesideTheTestBundle() throws {
    let emptyPackage = FileManager.default.temporaryDirectory
      .appendingPathComponent("nobuild-\(UUID().uuidString)/Tests/AgentMailKitTests/File.swift")

    let found = try Binaries.path("agent-mail", file: emptyPackage.path)

    #expect(
      FileManager.default.isExecutableFile(atPath: found),
      "the program of the running build is used: \(found)")
    #expect(!found.hasPrefix(emptyPackage.path), "it was not searched under the empty package")
  }

  @Test func test_path_unknownProgram_isTheClearError() {
    #expect(throws: BinaryMissing.self, "a program nobody built is an error, not a skip") {
      _ = try Binaries.path("no-such-program")
    }
  }
}
