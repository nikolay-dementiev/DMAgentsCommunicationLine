import Foundation
import Testing

@Suite struct HarnessBinaryLookupTests {
  @Test func test_binaryPath_packageWithoutABuildFolder_findsTheProgramOfTheRunningBuild() throws {
    let emptyPackage = FileManager.default.temporaryDirectory
      .appendingPathComponent("nobuild-\(UUID().uuidString)/Tests/AgentMailCLITests/File.swift")

    let found = try World.binaryPath(file: emptyPackage.path)

    #expect(
      FileManager.default.isExecutableFile(atPath: found),
      "the program of the running build is used: \(found)")
  }
}
