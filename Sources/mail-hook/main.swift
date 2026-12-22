import AgentMailShared
import AgentMailHook
import Foundation

// A client that stopped listening must not end the program with a signal.
signal(SIGPIPE, SIG_IGN)

let arguments = Array(CommandLine.arguments.dropFirst())
let isStop = HookArguments.Command(rawValue: arguments.first ?? "")?.isHookEvent ?? false

let groups = ProcessGroups()
// The children are in groups of their own: a signal that ends this program does not reach them.
let endingSignals = [SIGHUP, SIGINT, SIGTERM].map { number in
  signal(number, SIG_IGN)
  let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
  source.setEventHandler { @Sendable [groups, isStop] in
    groups.killAll()
    _exit(isStop ? 0 : 128 + number)
  }
  source.resume()
  return source
}
// Only the hook has to end in time; a person waits for the other commands.
let deadline =
  isStop
  ? HardDeadline(after: HookLimits.deadline) { [groups] in
    HardDeadline.expire(
      fallback: .milliseconds(500), kill: { groups.killAll() },
      record: { HookApp.record("the deadline passed", for: arguments) }, end: { _exit(0) })
  } : nil

// The home of the account, whatever the environment says.
guard let account = getpwuid(getuid()),
  let home = account.pointee.pw_dir.map({ String(cString: $0) })
else {
  HookProgram.say(["the account of this process is not known"])
  exit(isStop ? 0 : 1)
}
setenv("HOME", home, 1)
for variable in ["CFFIXED_USER_HOME", "AGENT_MAIL_SETTINGS_DIR", "AGENT_MAIL_STATE_DIR"] {
  unsetenv(variable)
}

guard let program = Bundle.main.executableURL?.resolvingSymlinksInPath() else {
  HookProgram.say(["the folder of this program is not known"])
  exit(isStop ? 0 : 1)
}

let status = await HookProgram.run(
  arguments, home: home, programs: program.deletingLastPathComponent().path,
  runner: ProcessGroupRunner(groups: groups),
  limits: .init(
    script: HookLimits.scriptTimeout, channel: HookLimits.channelTimeout,
    presence: HookLimits.presenceTimeout),
  output: 1, environment: ProcessInfo.processInfo.environment,
  input: { try BoundedInput.read(0, limit: HookLimits.inputBytes) },
  commit: {
    guard deadline?.commit() ?? true else {
      // The thread of the deadline may not get its line out before this run has ended.
      HookApp.record("the deadline passed", for: arguments)
      return false
    }
    // Recording the turn and saying it have a bound of their own: a claim that is never said
    // loses one wake, which is the safe side.
    if isStop {
      _ = HardDeadline(after: HookLimits.commitBudget) {
        HardDeadline.expire(
          fallback: .milliseconds(500), kill: {},
          record: { HookApp.record("the answer ran out of time", for: arguments) },
          end: { _exit(0) })
      }
    }
    return true
  })
exit(status)
