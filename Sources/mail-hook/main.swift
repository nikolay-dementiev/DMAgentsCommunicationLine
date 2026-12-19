import AgentMailAdapters
import AgentMailHook
import Foundation

// A client that stopped listening must not end the program with a signal.
signal(SIGPIPE, SIG_IGN)

/// False when the reader is gone or the descriptor cannot take it.
@discardableResult
func write(_ data: Data, to descriptor: Int32) -> Bool {
  var rest = data[...]
  while !rest.isEmpty {
    let count = rest.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
    if count < 0, errno == EINTR { continue }
    guard count > 0 else { return false }
    rest = rest.dropFirst(count)
  }
  return true
}

func say(_ lines: [String]) {
  for line in lines { write(Data("mail-hook: \(line)\n".utf8), to: 2) }
}

let arguments = Array(CommandLine.arguments.dropFirst())
let isStop = ["stop", "session-start", "prompt", "session-end"].contains(arguments.first ?? "")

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
  say(["the account of this process is not known"])
  exit(isStop ? 0 : 1)
}
setenv("HOME", home, 1)
for variable in ["CFFIXED_USER_HOME", "AGENT_MAIL_SETTINGS_DIR", "AGENT_MAIL_STATE_DIR"] {
  unsetenv(variable)
}

guard let program = Bundle.main.executableURL?.resolvingSymlinksInPath() else {
  say(["the folder of this program is not known"])
  exit(isStop ? 0 : 1)
}

let app = HookApp(
  home: home, programs: program.deletingLastPathComponent().path,
  runner: ProcessGroupRunner(groups: groups))
let result = await app.run(
  arguments, environment: ProcessInfo.processInfo.environment,
  input: { try BoundedInput.read(0, limit: HookLimits.inputBytes) },
  commit: {
    guard deadline?.commit() ?? true else { return false }
    // Recording the turn and saying it have a bound of their own: a claim that is never said
    // loses one wake, which is the safe side.
    if isStop { _ = HardDeadline(after: HookLimits.commitBudget) { _exit(0) } }
    return true
  })
say(result.complaints)
if let output = result.output, !write(output + Data("\n".utf8), to: 1), isStop {
  HookApp.record("the answer could not be written; the turn is not forced", for: arguments)
}
exit(result.status)
