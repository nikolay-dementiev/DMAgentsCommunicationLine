import CommunicationLineStart
import CommunicationLineSystem
import Darwin
import Dispatch
import Foundation

// The composition root: signals, the process table and the standard streams.
let ended = DispatchSemaphore(value: 0)
signal(SIGTERM, SIG_IGN)
signal(SIGINT, SIG_IGN)
// A write to a socket or a pipe nobody reads is an error there, never the end of the program.
signal(SIGPIPE, SIG_IGN)
let sources = [SIGTERM, SIGINT].map { number in
  let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
  source.setEventHandler { ended.signal() }
  source.resume()
  return source
}

var cancelled = false
let status = StarterProgram.run(
  arguments: Array(CommandLine.arguments.dropFirst()),
  surroundings: StarterProgram.Surroundings(
    processes: SystemProcessInspector(),
    programPath: (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
      .resolvingSymlinksInPath().path,
    isCancelled: {
      if !cancelled, ended.wait(timeout: .now()) == .success { cancelled = true }
      return cancelled
    },
    // A signal ends the wait at once.
    pause: { if ended.wait(timeout: .now() + $0) == .success { cancelled = true } },
    output: { print($0) },
    complain: { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }))
sources.forEach { $0.cancel() }
exit(status)
