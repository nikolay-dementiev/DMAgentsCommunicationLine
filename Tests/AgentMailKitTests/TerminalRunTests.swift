import Testing

@Suite struct TerminalRunTests {
  private func echo(readDelay: Duration) async throws -> (status: Int32, printed: String) {
    let run = try TerminalRun(
      executable: "/bin/echo", arguments: ["the last line"], environment: ["PATH": "/usr/bin:/bin"],
      readDelay: readDelay)
    return await run.finish()
  }

  @Test func nothingTheChildPrintedIsLostWhenTheReaderIsSlowerThanTheExit() async throws {
    let result = try await echo(readDelay: .milliseconds(500))

    #expect(result.status == 0, "echo ran: \(result.printed)")
    #expect(result.printed.contains("the last line"), "got \(result.printed.debugDescription)")
  }

  @Test func theTerminalStaysOpenUntilTheHarnessHasTheOutputOfAChildThatEnded() async throws {
    let run = try TerminalRun(
      executable: "/bin/echo", arguments: ["the last line"], environment: ["PATH": "/usr/bin:/bin"])
    let shown = await run.waitFor("the last line")
    try await Task.sleep(for: .milliseconds(500))

    #expect(shown, "got \(run.printed.debugDescription)")
    #expect(run.isRunning, "a terminal that closes with its child can drop what the child printed")
    let result = await run.finish()
    #expect(result.status == 0, "the status of the child is kept: \(result.printed)")
  }
}
