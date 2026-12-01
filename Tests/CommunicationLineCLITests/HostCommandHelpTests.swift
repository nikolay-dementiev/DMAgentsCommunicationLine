import CommunicationLineCLI
import CommunicationLineInstall
import Foundation
import Testing

/// The help of the commands that act on the host. It is tested in process, so that a defect which
/// runs the command instead of printing its help meets a recording launchd and a temporary home,
/// never the account that runs the tests.
struct HostCommandHelpTests {
  private static let commands = [
    ["install"], ["uninstall"], ["owner", "recover"], ["agent", "add"], ["family", "migrate"],
  ]

  @Test func test_help_ofEveryHostCommand_printsTheHelpAndReachesNeitherHostNorLaunchd() throws {
    for words in Self.commands {
      for form in 0..<4 {
        let world = try HostWorld()
        let arguments = [
          words + ["--help"], words + ["-h"], ["help"] + words,
          words + world.options(for: words) + ["--help"],
        ][form]

        let status = world.run(arguments)

        let name = "\(words.joined(separator: " ")), form \(form)"
        #expect(status == 0, "\(name) exits 0: \(world.errors)")
        #expect(
          world.output.contains("commline \(words.joined(separator: " "))"),
          "\(name) prints the help: \(world.output)")
        #expect(world.errors.isEmpty, "\(name) writes nothing to stderr")
        #expect(world.host.calls.isEmpty, "\(name) makes no host call: \(world.host.calls)")
        #expect(
          world.launchd.calls.isEmpty, "\(name) asks nothing of launchd: \(world.launchd.calls)")
        let left = try FileManager.default.contentsOfDirectory(atPath: world.home)
        #expect(left.isEmpty, "\(name) leaves the home folder empty: \(left)")
      }
    }
  }
}

/// The home the host commands work in without `--home` is the one they are given.
struct HostCommandHomeTests {
  @Test func test_withoutAHomeOption_theCommandsWorkInTheHomeTheyWereGiven() throws {
    let world = try HostWorld()
    // A job of another home makes the install stop before its first write, wherever it looks.
    world.launchd.holds(
      LoadedJob(plistPath: "/tmp/clh-other/l.plist", programPath: "/tmp/clh-other/service"))

    let status = world.run(["install"])

    #expect(status == CommandExitStatus.failure.rawValue, "refused with the failure status")
    #expect(
      world.errors.contains("this home is \(world.home)"),
      "the home that was given, not the one of the account: \(world.errors)")
    #expect(world.launchd.calls == ["print"], "launchd is only asked")
    let left = try FileManager.default.contentsOfDirectory(atPath: world.home)
    #expect(left.isEmpty, "nothing was written: \(left)")
  }
}
