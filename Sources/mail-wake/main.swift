import AgentMailCommlineChannel
import AgentMailShared
import AgentMailHook
import AgentMailKit
import AgentMailNotifierExchange
import AgentMailWake
import AgentMailWakeState
import Foundation

// A closed terminal or a closed pipe must not end the program with a signal.
signal(SIGPIPE, SIG_IGN)

// The home of the account, whatever the environment says.
guard let account = getpwuid(getuid()),
  let home = account.pointee.pw_dir.map({ String(cString: $0) })
else {
  FileHandle.standardError.write(Data("mail-wake: the account of this process is not known\n".utf8))
  exit(1)
}
setenv("HOME", home, 1)
for variable in ["CFFIXED_USER_HOME", "AGENT_MAIL_SETTINGS_DIR", "AGENT_MAIL_STATE_DIR"] {
  unsetenv(variable)
}

let paths = WakePaths(home: home)
let groups = ProcessGroups()
// The children are in groups of their own: a signal that ends this program does not reach them.
let endingSignals = [SIGHUP, SIGINT, SIGTERM].map { number in
  signal(number, SIG_IGN)
  let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
  source.setEventHandler { @Sendable [groups] in
    groups.killAll()
    _exit(0)
  }
  source.resume()
  return source
}

let runner = ProcessGroupRunner(groups: groups)
let notifier = ProgramNotifier(paths: NotifierPaths(home: home), runner: runner)
let loadMaster: @Sendable () throws -> MasterFile = {
  try MasterStore(
    directory: paths.settingsDir, writer: AtomicMasterWriter(), clock: SystemWallClock()
  ).load().file
}

let runLoop: @Sendable () async -> Int32 = {
  let directory = ProcessCommlineDirectory(
    runner: CommlineBinaryGuard(inner: runner), timeout: WakeLimits.childTimeout)
  let engine = WakeEngine(
    WakeDependencies(
      loadMaster: loadMaster, loadConfig: { try WakeConfigStore(path: paths.wakeConfig).load() },
      makeListSource: { ListSource(master: $0, directory: directory) },
      makeFileSource: { FileSource(master: $0) }, notifier: notifier,
      stateStore: WakeStateStore(path: paths.state),
      heartbeat: HeartbeatFile(path: paths.heartbeat), log: WakeLog(path: paths.log)))
  let program = Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? paths.program
  return await WakeRunner(
    engine: engine, lockPath: paths.lock, watch: FileBinaryWatch(path: program),
    log: WakeLog(path: paths.log), now: { Date() },
    sleep: { duration in
      do {
        try await Task.sleep(for: duration)
        return true
      } catch {
        return false
      }
    }
  ).run()
}

let app = WakeApp(
  WakeAppDependencies(
    paths: paths, now: { Date() }, notifier: notifier, loadMaster: loadMaster,
    permission: { try notifier.permission() }, runLoop: runLoop))
let result = await app.run(Array(CommandLine.arguments.dropFirst()))
FileHandle.standardOutput.write(Data(result.stdout.utf8))
FileHandle.standardError.write(Data(result.stderr.utf8))
exit(result.status)
