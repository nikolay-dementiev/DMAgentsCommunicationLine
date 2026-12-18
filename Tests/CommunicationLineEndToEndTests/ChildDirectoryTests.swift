import Foundation
import Testing

@Suite(.timeLimit(.minutes(10))) struct ChildDirectoryTests {
  private let program = URL(fileURLWithPath: "/usr/bin/true")

  @Test func test_aWorkingDirectoryThatIsNotAFolder_isRefusedWithAnError() throws {
    let scratch = ShortFolder()
    try FileManager.default.createDirectory(at: scratch.url, withIntermediateDirectories: true)
    let aFile = scratch.url.appendingPathComponent("plain")
    try Data().write(to: aFile)
    let notFolders: [(String, URL)] = [
      ("a folder that does not exist", scratch.url.appendingPathComponent("missing")),
      ("an address with an empty path", URL(string: "file://")!),
      ("a file", aFile),
      ("a web address", URL(string: "https://example.test/")!),
    ]

    for (what, directory) in notFolders {
      #expect(throws: ProcessError.self, "\(what) is refused, not raised as an exception") {
        _ = try Child(program, [], directory: directory)
      }
    }
  }

  @Test func test_aWorkingDirectoryThatIsAFolder_isUsed() async throws {
    let scratch = ShortFolder()
    try FileManager.default.createDirectory(at: scratch.url, withIntermediateDirectories: true)

    let child = try Child(URL(fileURLWithPath: "/bin/pwd"), [], directory: scratch.url)
    let status = await child.waitForExit()

    #expect(status == 0, "the child ran in the folder: \(child.standardError)")
    #expect(
      child.standardOutput.contains(scratch.url.lastPathComponent),
      "it ran there: \(child.standardOutput)")
  }
}
