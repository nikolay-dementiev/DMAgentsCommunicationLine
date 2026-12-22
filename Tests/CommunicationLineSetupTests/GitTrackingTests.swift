import CommunicationLineSetup
import Foundation
import Testing

/// Answers by program name and keeps what it was asked.
private final class Programs: StatusRunner, @unchecked Sendable {
  /// By the name of the program, and for git by its subcommand.
  var statuses: [String: Int32] = [:]
  private(set) var asked: [[String]] = []

  func status(of program: String, _ arguments: [String]) -> Int32? {
    asked.append([program] + arguments)
    let subcommand = arguments.first { ["ls-files", "check-ignore"].contains($0) }
    return statuses[subcommand ?? URL(fileURLWithPath: program).lastPathComponent]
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

    let state = GitTracking(runner: programs).state(of: fixture.home.path + "/CLAUDE.md")

    #expect(state == .free, "there is no repository to publish it")
    #expect(programs.asked.isEmpty, "so git is not asked")
  }

  @Test(
    arguments: [
      (0, 0, "tracked"), (128, 0, "tracked"), (1, 0, "free"), (1, 1, "notIgnored"),
      (1, 128, "tracked"),
    ] as [(Int32, Int32, String)])
  func test_gitsAnswers_areTaken(listed: Int32, ignored: Int32, expected: String) throws {
    let fixture = try SetupFixture()
    let file = try repository(fixture)
    let programs = Programs()
    programs.statuses = ["xcode-select": 0, "ls-files": listed, "check-ignore": ignored]

    let state = GitTracking(runner: programs).state(of: file)

    #expect(String(describing: state).hasPrefix(expected), "only a plain yes lets it be written")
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

    #expect(GitTracking(runner: programs).state(of: file) == .tracked, "it cannot be told")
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

    let tracked = folder.appendingPathComponent("tracked.md").path
    #expect(probe.state(of: tracked) == .tracked, "in the index")
    let local = folder.appendingPathComponent("local.md").path
    #expect(
      String(describing: probe.state(of: local)).hasPrefix("notIgnored"), "the next add takes it")
    #expect(!FileManager.default.fileExists(atPath: marker.path), "the program was not run")
  }
}
