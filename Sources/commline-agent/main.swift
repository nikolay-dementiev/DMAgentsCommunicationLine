import CommunicationLineCLI
import CommunicationLineInstall
import CommunicationLineWire
import Foundation

let executableFolder = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
  .resolvingSymlinksInPath().deletingLastPathComponent()

// The key comes from its file only, and nobody is asked anything.
let runner = CommandRunner(
  connect: { WholeListConnection(SocketServiceConnection(socketPath: $0)) },
  tokenReader: TokenReader(standardInput: { nil }),
  standardOutput: { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) },
  standardError: StandardStreams.writeError,
  host: SystemHostCommands(
    executableFolder: executableFolder,
    defaultHome: FileManager.default.homeDirectoryForCurrentUser, launchd: SystemLaunchd(),
    hasTerminal: { false }, environment: [:], askPerson: { _ in nil }))

exit(AgentEntry(runner: runner).run(Array(CommandLine.arguments.dropFirst())))
