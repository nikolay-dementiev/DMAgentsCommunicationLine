import Testing

@Suite struct TerminalRunTests {
  @Test func nothingTheChildPrintedIsLostWhenTheReaderIsSlowerThanTheExit() async throws {
    let run = try TerminalRun(
      executable: "/bin/echo", arguments: ["the last line"], environment: ["PATH": "/usr/bin:/bin"],
      readDelay: .milliseconds(500))

    let result = await run.finish()

    #expect(result.status == 0, "echo ran: \(result.printed)")
    #expect(result.printed.contains("the last line"), "got \(result.printed.debugDescription)")
  }
}
