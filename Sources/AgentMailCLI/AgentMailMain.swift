import Foundation

public enum AgentMailMain {
  /// Runs one command line and returns the exit status. SIGTERM, SIGINT and SIGHUP cancel the work
  /// so that a waiter stops its child before the process ends.
  public static func run(arguments: [String]) async -> Int32 {
    let app = AgentMailApp(
      environment: ProcessInfo.processInfo.environment,
      readStdin: { FileHandle.standardInput.readDataToEndOfFile() })
    let work = Task { await app.run(arguments: arguments) }
    let sources = [SIGTERM, SIGINT, SIGHUP].map { number -> DispatchSourceSignal in
      signal(number, SIG_IGN)
      let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
      // The first signal cancels the work; a second one takes the default action, so a read that
      // cannot be cancelled (standard input) never traps the process.
      source.setEventHandler {
        work.cancel()
        signal(number, SIG_DFL)
      }
      source.resume()
      return source
    }
    let outcome = await work.value
    sources.forEach { $0.cancel() }
    FileHandle.standardOutput.write(Data(outcome.rendered.stdout.utf8))
    FileHandle.standardError.write(Data(outcome.rendered.stderr.utf8))
    return outcome.status
  }
}
