import CommunicationLineCLI
import CommunicationLineInstall
import CommunicationLineWire
import Foundation

let executableFolder = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
  .resolvingSymlinksInPath().deletingLastPathComponent()

/// This program runs no command of the machine; should one ever reach it, it cannot touch launchd.
struct NoLaunchd: LaunchdControl {
  struct Refused: Error {}

  func loadedJob(label: String, userID: UInt32) throws -> LoadedJob? { throw Refused() }
  func bootstrap(plist: URL, userID: UInt32) throws { throw Refused() }
  func bootout(label: String, userID: UInt32) throws { throw Refused() }
}

// The key comes from its file only, and nobody is asked anything.
let runner = CommandRunner(
  connect: { WholeListConnection(SocketServiceConnection(socketPath: $0)) },
  tokenReader: TokenReader(standardInput: { nil }),
  standardOutput: { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) },
  standardError: StandardStreams.writeError,
  host: SystemHostCommands(
    executableFolder: executableFolder,
    defaultHome: FileManager.default.homeDirectoryForCurrentUser, launchd: NoLaunchd(),
    hasTerminal: { false }, environment: [:], askPerson: { _ in nil }))

exit(AgentEntry(runner: runner).run(Array(CommandLine.arguments.dropFirst())))
