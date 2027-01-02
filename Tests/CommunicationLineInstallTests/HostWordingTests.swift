import CommunicationLineInstall
import CommunicationLineWire
import Foundation
import Testing

/// What a failed install, uninstall or recovery says about launchd and about the service: what
/// failed, on which target, whether the service of this home is running now, and what to do next.
/// Every test runs on a temporary home with a launchd that only records and fails on cue.
struct HostWordingTests {
  private static let target = "gui/501/com.commline.service"

  private struct World {
    let home: TemporaryHome
    let executables: TemporaryHome
    let layout: HostLayout
    let launchd = RecordingLaunchd()

    init() throws {
      home = try TemporaryHome()
      executables = try TemporaryHome()
      layout = HostLayout(home: home.url)
      for name in ["commline", "commline-agent", "commline-service", "commline-starter"] {
        FileManager.default.createFile(
          atPath: executables.url.appendingPathComponent(name).path, contents: Data(name.utf8))
      }
      try writeFakeMailPrograms(in: executables.url)
    }

    func installer(ready: any ServiceReadiness = AlwaysReady()) -> Installer {
      let service = FakeOwnerService()
      return Installer(
        layout: layout, executableFolder: executables.url, userID: 501, launchd: launchd,
        readiness: ready, connect: { _ in service })
    }

    var uninstaller: Uninstaller {
      Uninstaller(
        layout: layout, userID: 501, launchd: launchd, pendingMail: ScriptedPendingCount([0]))
    }

    func recovery(ready: any ServiceReadiness = AlwaysReady()) -> OwnerRecovery {
      OwnerRecovery(layout: layout, userID: 501, launchd: launchd, readiness: ready)
    }

    func message(of work: () throws -> Void) -> String {
      do {
        try work()
        Issue.record("the command did not fail")
        return ""
      } catch {
        return "\(error)"
      }
    }
  }

  // MARK: - install

  @Test func test_install_aFileFailureAfterTheStop_saysTheServiceIsStopped_andHowToStartIt() throws
  {
    let world = try World()
    _ = try world.installer().install()
    let program = world.executables.url.appendingPathComponent("commline-service")
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: program.path)

    let text = world.message { _ = try world.installer().install() }

    #expect(text.hasPrefix("a file could not be written: "), "the file error comes first: \(text)")
    #expect(
      text.hasSuffix(
        "; the service of this home was stopped and is not running: run commline install again "
          + "to start it"), "it says the service is stopped and what to run: \(text)")
  }

  @Test func test_install_aFileFailureWhenNothingWasStopped_isUnchanged() throws {
    let world = try World()
    let program = world.executables.url.appendingPathComponent("commline-service")
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: program.path)

    let text = world.message { _ = try world.installer().install() }

    #expect(text.hasPrefix("a file could not be written: "), "the file error: \(text)")
    #expect(!text.contains("was stopped"), "the service was not stopped by this run: \(text)")
  }

  @Test func test_install_theBootstrapFails_namesTheTargetThePlistAndTheNextStep() throws {
    let world = try World()
    world.launchd.failsToBootstrap([.launchd("bootstrap failed (5): Input/output error")])

    let text = world.message { _ = try world.installer().install() }

    let start = "launchd could not start the service \(Self.target) "
    let from = "from \(world.layout.plistURL.path): bootstrap failed (5): Input/output error; "
    let next = "the programs and the plist are written and the service is not running; "
    let expected = start + from + next + "run commline install again"
    #expect(text == expected, "what failed, the target, and the next step: \(text)")
  }

  @Test func test_install_aLaunchdThatCannotBeRun_isNotAFileWriteError() throws {
    let world = try World()
    world.launchd.failsToBootstrap([.launchdNotRun("no such file")])

    let text = world.message { _ = try world.installer().install() }

    #expect(!text.hasPrefix("a file could not be written"), "a launchd failure: \(text)")
    #expect(text.contains("launchd could not be run: no such file"), "it says what failed: \(text)")
  }

  // MARK: - uninstall

  @Test func test_uninstall_aFileFailureAfterTheStop_saysTheServiceIsStopped() throws {
    let world = try World()
    _ = try world.installer().install()
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o500], ofItemAtPath: world.layout.binFolder.path)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: world.layout.binFolder.path)
    }

    let text = world.message { _ = try world.uninstaller.uninstall(deleteData: false) }

    #expect(text.hasPrefix("a file could not be removed: "), "the file error comes first: \(text)")
    #expect(
      text.hasSuffix(
        "; the service of this home was stopped: run commline install to start it again"),
      "it says the service is stopped and how to start it: \(text)")
  }

  // MARK: - owner recover

  @Test func test_recover_theFinalBootstrapFails_saysTheTokenWasReplacedAndWhere() throws {
    let world = try World()
    _ = try world.installer().install()
    world.launchd.failsToBootstrap([
      .launchd("bootstrap failed (5): Input/output error")
    ])

    let text = world.message { _ = try world.recovery().recover() }

    let replaced = "the owner token was replaced and is in \(world.layout.ownerTokenURL.path), "
    let refused = "but the service could not be started: launchd refused the request: "
    let expected = replaced + refused + "bootstrap failed (5): Input/output error; "
    #expect(
      text == expected + "run commline install to start it",
      "the token is already replaced, and where it is: \(text)")
    let token = try String(contentsOf: world.layout.ownerTokenURL, encoding: .utf8)
      .trimmingCharacters(in: .newlines)
    #expect(!text.contains(token), "the new token is never in the message")
  }

  @Test func test_recover_theServiceDoesNotAnswer_saysTheTokenWasReplacedAndWhere() throws {
    let world = try World()
    _ = try world.installer().install()

    let text = world.message { _ = try world.recovery(ready: NeverReady()).recover() }

    #expect(
      text.hasPrefix(
        "the owner token was replaced and is in \(world.layout.ownerTokenURL.path); "
          + "the service did not start: "), "the token is already replaced: \(text)")
    #expect(text.hasSuffix("see \(world.layout.logURL.path)"), "and the log is named: \(text)")
  }
}

// MARK: - launchctl

private struct Unrunnable: Error, CustomStringConvertible {
  var description: String { "no such file" }
}

private struct ThrowingRunner: CommandRunning {
  func run(_ executable: String, _ arguments: [String]) throws -> CommandResult {
    throw Unrunnable()
  }
}

private final class FixedRunner: CommandRunning, @unchecked Sendable {
  let status: Int32
  let output: String
  init(_ status: Int32, _ output: String) {
    self.status = status
    self.output = output
  }
  func run(_ executable: String, _ arguments: [String]) throws -> CommandResult {
    CommandResult(status: status, output: output)
  }
}

struct LaunchdWordingTests {
  private let plist = URL(fileURLWithPath: "/tmp/cli-x/com.commline.service.plist")

  @Test func test_print_anyFailureButNotFound_saysItCouldNotTellWhetherTheServiceIsLoaded() {
    let launchd = SystemLaunchd(runner: FixedRunner(112, "no domain"))

    #expect(
      throws: InstallError.launchdAnswerUnreadable(
        target: "gui/501/l", reason: "print failed (112): no domain")
    ) {
      _ = try launchd.loadedJob(label: "l", userID: 501)
    }
    let error = InstallError.launchdAnswerUnreadable(
      target: "gui/501/l", reason: "print failed (112): no domain")
    let sentence = "launchd could not say whether the service gui/501/l is loaded: "
    let reason = "print failed (112): no domain; nothing was changed; "
    let next = "fix the graphical session of this account and run the command again"
    #expect(
      "\(error)" == sentence + reason + next, "the sentence names the target and the next step")
  }

  @Test func test_aLaunchctlThatCannotBeStarted_isALaunchdFailure_forEveryCall() {
    let launchd = SystemLaunchd(runner: ThrowingRunner())

    #expect(throws: InstallError.launchdNotRun("no such file"), "print") {
      _ = try launchd.loadedJob(label: "l", userID: 501)
    }
    #expect(throws: InstallError.launchdNotRun("no such file"), "bootstrap") {
      try launchd.bootstrap(plist: plist, userID: 501)
    }
    #expect(throws: InstallError.launchdNotRun("no such file"), "bootout") {
      try launchd.bootout(label: "l", userID: 501)
    }
    #expect(
      "\(InstallError.launchdNotRun("no such file"))" == "launchd could not be run: no such file",
      "the sentence")
  }
}
