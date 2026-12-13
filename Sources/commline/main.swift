import CommunicationLineCLI
import CommunicationLineInstall
import CommunicationLineWire
import Darwin
import Foundation

let executableFolder = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
  .resolvingSymlinksInPath().deletingLastPathComponent()

let runner = CommandRunner(
  connect: { SocketServiceConnection(socketPath: $0) },
  tokenReader: TokenReader(standardInput: { readLine(strippingNewline: true) }),
  standardOutput: { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) },
  // Not `FileHandle`, which ends the process when the write fails: after a closed terminal the
  // exit status is all that is left to carry the failure.
  standardError: { fputs($0 + "\n", stderr) },
  host: SystemHostCommands(
    executableFolder: executableFolder,
    defaultHome: FileManager.default.homeDirectoryForCurrentUser, launchd: SystemLaunchd()))

exit(runner.run(Array(CommandLine.arguments.dropFirst())))
