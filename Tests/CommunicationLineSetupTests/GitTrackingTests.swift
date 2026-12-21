import CommunicationLineSetup
import Foundation
import Testing

/// Answers by program name and keeps what it was asked.
private final class Programs: StatusRunner, @unchecked Sendable {
  var statuses: [String: Int32] = [:]
  private(set) var asked: [[String]] = []

  func status(of program: String, _ arguments: [String]) -> Int32? {
    asked.append([program] + arguments)
    return statuses[URL(fileURLWithPath: program).lastPathComponent]
  }
}

struct GitTrackingTests {
  private func repository(_ fixture: SetupFixture) throws -> String {
    let folder = fixture.home.appendingPathComponent("work")
    try fixture.write("", to: folder.appendingPathComponent(".git/HEAD"))
    try fixture.write("notes\n", to: folder.appendingPathComponent("docs/CLAUDE.md"))
    return folder.appendingPathComponent("docs/CLAUDE.md").path
  }

  @Test func test_outsideAWorkTree_nothingIsRun() throws {
    let fixture = try SetupFixture()
    let programs = Programs()

    let tracked = GitTracking(runner: programs).isTracked(fixture.home.path + "/CLAUDE.md")

    #expect(!tracked, "there is no repository to publish it")
    #expect(programs.asked.isEmpty, "so git is not asked")
  }

  @Test(arguments: [(0, true), (1, false), (128, true)] as [(Int32, Bool)])
  func test_gitsAnswer_isTaken(status: Int32, tracked: Bool) throws {
    let fixture = try SetupFixture()
    let file = try repository(fixture)
    let programs = Programs()
    programs.statuses = ["xcode-select": 0, "git": status]

    #expect(GitTracking(runner: programs).isTracked(file) == tracked, "1 alone says no")
    let git = try #require(programs.asked.last)
    #expect(git.first == "/usr/bin/git", "asked by its path")
    #expect(git.contains("core.fsmonitor=false"), "no program of the repository is run")
    #expect(git.contains("--no-optional-locks"), "nothing of the repository is written")
    #expect(git.suffix(2) == ["--", "docs/CLAUDE.md"], "the file, from the top of the tree")
  }

  @Test func test_withoutDeveloperTools_gitIsNotStarted_andTheFileCountsAsTracked() throws {
    let fixture = try SetupFixture()
    let file = try repository(fixture)
    let programs = Programs()
    programs.statuses = ["xcode-select": 2]

    #expect(GitTracking(runner: programs).isTracked(file), "it cannot be told")
    #expect(
      programs.asked == [["/usr/bin/xcode-select", "-p"]],
      "the git shim would open an install window")
  }

  @Test func test_aRealRepository_isAskedWithoutRunningWhatItNames() throws {
    let fixture = try SetupFixture()
    let folder = fixture.home.appendingPathComponent("real")
    let marker = fixture.home.appendingPathComponent("ran")
    let hook = fixture.home.appendingPathComponent("hook.sh")
    try fixture.write("#!/bin/sh\ntouch '\(marker.path)'\n", to: hook, mode: 0o700)
    try fixture.write("in\n", to: folder.appendingPathComponent("tracked.md"))
    try fixture.write("out\n", to: folder.appendingPathComponent("local.md"))
    let git = { (words: [String]) in
      QuietPrograms().status(of: "/usr/bin/git", ["-C", folder.path] + words)
    }
    #expect(git(["init", "-q"]) == 0, "a repository")
    #expect(git(["add", "tracked.md"]) == 0, "with one file in its index")
    #expect(git(["config", "core.fsmonitor", hook.path]) == 0, "that names a program")

    let probe = GitTracking()

    #expect(probe.isTracked(folder.appendingPathComponent("tracked.md").path), "in the index")
    #expect(!probe.isTracked(folder.appendingPathComponent("local.md").path), "not in it")
    #expect(!FileManager.default.fileExists(atPath: marker.path), "the program was not run")
  }
}
