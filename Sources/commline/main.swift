import CommunicationLineCLI
import CommunicationLineInstall
import CommunicationLineWire
import Darwin
import Foundation

let executableFolder = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
  .resolvingSymlinksInPath().deletingLastPathComponent()

/// A write that fails must not end the process: after a closed terminal, or once the reader of a
/// pipe is gone, the exit status is all that is left to carry the failure. So not `FileHandle`,
/// which ends the process on a failed write, and no SIGPIPE while writing.
func writeToStandardError(_ line: String) {
  let previous = signal(SIGPIPE, SIG_IGN)
  fputs(line + "\n", stderr)
  _ = signal(SIGPIPE, previous)
}

/// The question goes to the terminal itself, so that standard output stays the answer of the command.
@Sendable func askOnTerminal(_ question: String) -> String? {
  guard let terminal = FileHandle(forWritingAtPath: "/dev/tty") else { return nil }
  do {
    try terminal.write(contentsOf: Data(question.utf8))
    try terminal.close()
  } catch {
    writeToStandardError("commline: the question cannot be shown: \(error)")
    return nil
  }
  return readLine(strippingNewline: true)
}

let runner = CommandRunner(
  connect: { WholeListConnection(SocketServiceConnection(socketPath: $0)) },
  tokenReader: TokenReader(standardInput: { readLine(strippingNewline: true) }),
  standardOutput: { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) },
  standardError: writeToStandardError,
  host: SystemHostCommands(
    executableFolder: executableFolder,
    defaultHome: FileManager.default.homeDirectoryForCurrentUser, launchd: SystemLaunchd(),
    hasTerminal: { isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1 },
    environment: ProcessInfo.processInfo.environment, askPerson: askOnTerminal))

exit(runner.run(Array(CommandLine.arguments.dropFirst())))
