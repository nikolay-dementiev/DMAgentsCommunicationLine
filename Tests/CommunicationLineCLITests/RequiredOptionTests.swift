import CommunicationLineCLI
import Testing

/// What the help calls optional is optional: a command line with every required part and nothing
/// else is never refused for a missing option.
struct RequiredOptionTests {
  private func smallestLine(_ spec: CommandSpec, token: String) -> [String] {
    var line = spec.words + spec.positionals.map { _ in "1" }
    let chosen = Set(spec.exactlyOneOf.compactMap(\.first))
    for option in spec.options where option.required || chosen.contains(option.name) {
      line.append("--\(option.name)")
      if option.takesValue { line.append("/tmp/cl-required") }
    }
    if spec.takesGlobalOptions { line += ["--store", "/tmp/cl-store", "--token-file", token] }
    return line
  }

  @Test(arguments: CommandSpecs.all.map(\.words))
  func test_aLineWithOnlyTheRequiredParts_missesNoOption(words: [String]) throws {
    let spec = try #require(CommandSpecs.all.first { $0.words == words }, "the command")
    let file = TokenFileFixture()
    defer { file.remove() }
    let harness = CLIHarness()

    _ = harness.run(smallestLine(spec, token: file.path))

    #expect(
      !harness.standardError.contains("is required"),
      "an option it cannot do without is declared required: \(harness.standardError)")
  }
}
