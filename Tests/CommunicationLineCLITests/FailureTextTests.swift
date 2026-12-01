import Testing

/// What a failing command line prints without `--json`, byte for byte, and its exit status.
/// Scripts and people read both.
struct FailureTextTests {
  private func expectText(of paths: [FailurePath]) {
    for path in paths {
      let harness = path.harness()

      let status = harness.run(path.arguments)

      #expect(status == path.status.rawValue, "\(path.name): exit status")
      #expect(
        harness.standardError == path.text.map { $0 + "\n" }.joined(),
        "\(path.name): standard error, line by line: \(harness.standardError)")
      #expect(harness.standardOutput.isEmpty, "\(path.name): nothing on standard output")
    }
  }

  @Test func test_aWrongCommandLine_printsItsSentenceAndWhereToReadMore() throws {
    let files = try FailureFiles()
    defer { #expect(throws: Never.self, "the fixture folder is removed") { try files.remove() } }

    expectText(of: FailurePath.usage(files))
  }
}
