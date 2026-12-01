import Foundation
import Testing

/// The guard of the spawn helper. The program started here is a stand-in that does nothing, never
/// the built `commline`: a broken guard must fail these tests, not act on the host.
struct HostCommandGuardTests {
  private let standIn = URL(fileURLWithPath: "/usr/bin/true")

  @Test(arguments: [
    ["install"], ["install", "--help"], ["install", "--home", "/tmp/clt-x"],
    ["uninstall", "--delete-data"], ["owner", "recover"],
    ["--json", "owner", "--home", "/tmp/clt-x", "recover"],
    ["agent", "add", "--family", "f", "--role", "agent", "--name", "a"],
    ["agent", "add", "--home", "/Library/clt-x"],
    ["family", "migrate", "--plan", "/tmp/clt-x/plan.json"],
    ["family", "migrate", "--home"],
    ["family", "migrate", "--home", "relative/folder"],
    ["family", "migrate", "--home", "/tmp/"],
    ["family", "migrate", "--home", "/tmp/clt-x/../../Library"],
    ["family", "migrate", "--home", "/tmp/clt-x", "--home", "/Library/clt-x"],
    ["family", "migrate", "--home=/Library/clt-x"],
    // A folder whose name ends in "role" is not a role option.
    ["--home", "/tmp/clt-role", "install"],
    ["--home", "/tmp/clt-role", "owner", "recover"],
    ["--name", "--role", "install"],
    // The command line takes these `--home` words as the value of the option before them.
    ["agent", "add", "--name", "--home=/tmp/clt-x"],
    ["agent", "add", "--family", "--home", "/tmp/clt-x"],
  ])
  func test_aCommandThatCouldReachTheHost_isNotStarted(_ arguments: [String]) {
    #expect(throws: HostCommandGuard.Refusal.self, "\(arguments) is refused") {
      _ = try Child(standIn, arguments)
    }
  }

  @Test(arguments: [
    ["--help"], ["owner", "init"], ["rule", "add", "A", "B"],
    ["principal", "create", "--family", "f", "--role", "agent", "--name", "a"],
    ["agent", "add", "--role", "agent", "--home", "/tmp/clt-x/home"],
    ["family", "migrate", "--plan", "p.json", "--home=/private/tmp/clt-x"],
    ["family", "migrate", "--home", NSTemporaryDirectory() + "clt-x"],
    ["family", "migrate", "--dry-run", "--home", "/tmp/clt-x/home"],
    ["rule", "add", "--from-role", "agent", "--to-role", "head"],
  ])
  func test_everyOtherCommand_isStarted(_ arguments: [String]) throws {
    let child = try Child(standIn, arguments)

    #expect(child.waitForExit(seconds: 10) == 0, "\(arguments) started and ended")
  }
}
