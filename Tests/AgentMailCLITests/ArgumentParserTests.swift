import AgentMailCLI
import Testing

private func parse(_ arguments: [String], environment: [String: String] = [:]) throws -> Invocation
{
  try ArgumentParser.parse(arguments, environment: environment)
}

@Suite struct ArgumentParserTests {
  @Test func everyOperationParses() throws {
    #expect(try parse(["--as", "a", "status"]).command == .status, "status")
    #expect(try parse(["--as", "a", "inbox"]).command == .inbox, "inbox")
    #expect(try parse(["--as", "a", "read", "k1"]).command == .read(key: "k1"), "read")
    #expect(try parse(["--as", "a", "ack", "k1"]).command == .ack(key: "k1"), "ack")
    #expect(try parse(["--as", "a", "resend", "id"]).command == .resend(mailID: "id"), "resend")
    #expect(
      try parse([
        "--as", "a", "send", "--to", "b", "--tag", "T", "--subject", "s", "--body-file", "-",
      ])
      .command == .send(to: "b", tag: "T", subject: "s", bodyFile: "-"),
      "send")
    #expect(
      try parse(["--as", "a", "wait"]).command == .wait(running: false, pollSeconds: nil), "wait")
    #expect(
      try parse(["--as", "a", "wait", "--running"]).command
        == .wait(running: true, pollSeconds: nil),
      "wait --running")
    #expect(
      try parse(["--as", "a", "wait", "--poll-seconds", "0.5"]).command
        == .wait(running: false, pollSeconds: 0.5),
      "the hidden poll option")
  }

  @Test func globalOptionsAndTheirDefaults() throws {
    let plain = try parse(["--as", "a", "status"])
    #expect(plain.agent == "a", "the agent")
    #expect(
      !plain.json && plain.settingsDir == nil && plain.stateDir == nil, "no extras by default")
    #expect(plain.channelTimeoutSeconds == 5, "five seconds by default")
    let full = try parse([
      "--as", "a", "--json", "--settings-dir", "/s", "--state-dir", "/t", "--channel-timeout",
      "0.25",
      "status",
    ])
    #expect(full.json, "--json")
    #expect(full.settingsDir == "/s" && full.stateDir == "/t", "directory flags")
    #expect(full.channelTimeoutSeconds == 0.25, "decimal seconds")
  }

  @Test func flagBeatsEnvironmentBeatsNothing() throws {
    let env = ["AGENT_MAIL_SETTINGS_DIR": "/env-s", "AGENT_MAIL_STATE_DIR": "/env-t"]
    let fromEnv = try parse(["--as", "a", "status"], environment: env)
    #expect(fromEnv.settingsDir == "/env-s" && fromEnv.stateDir == "/env-t", "environment is used")
    let fromFlag = try parse(
      ["--as", "a", "--settings-dir", "/flag-s", "--state-dir", "/flag-t", "status"],
      environment: env)
    #expect(fromFlag.settingsDir == "/flag-s" && fromFlag.stateDir == "/flag-t", "the flag wins")
  }

  @Test func aRepeatedSendOptionIsAUsageError() {
    let line = [
      "--as", "a", "send", "--to", "b", "--to", "c", "--tag", "T", "--subject", "s",
      "--body-file", "-",
    ]
    #expect(
      throws: UsageError("send takes --to only once"),
      "the second --to must not silently replace the first"
    ) {
      _ = try ArgumentParser.parse(line, environment: [:])
    }
  }

  @Test func wrongCommandLinesAreUsageErrors() {
    let bad: [[String]] = [
      [],
      ["status"],
      ["--as", "a"],
      ["--as", "a", "bogus"],
      ["--as", "a", "--bogus", "status"],
      ["--as", "a", "status", "extra"],
      ["--as", "a", "read"],
      ["--as", "a", "ack"],
      ["--as", "a", "resend"],
      ["--as", "a", "send", "--to", "b"],
      ["--as", "a", "send", "--to", "b", "--tag", "T", "--subject", "s"],
      [
        "--as", "a", "send", "--to", "b", "--tag", "T", "--subject", "s", "--body-file", "-", "--x",
      ],
      ["--as", "a/b", "status"],
      ["--as", ".hidden", "status"],
      ["--as", "", "status"],
      ["--as", "a", "--channel-timeout", "0", "status"],
      ["--as", "a", "--channel-timeout", "abc", "status"],
      ["--as", "a", "--settings-dir"],
      ["--as", "a", "send", "--to", "b", "--tag", "T\nX", "--subject", "s", "--body-file", "-"],
      ["--as", "a", "send", "--to", "b", "--tag", "T", "--subject", "s\nt", "--body-file", "-"],
      ["--as", "a", "wait", "--poll-seconds", "-1"],
    ]
    for arguments in bad {
      #expect(throws: UsageError.self, "must be refused: \(arguments)") {
        _ = try parse(arguments)
      }
    }
  }
  @Test(arguments: ["", "a:b", "a[b", "a]b", "a\nb"])
  func aTagThatWouldBreakAHeaderIsAUsageError(tag: String) {
    #expect(throws: UsageError.self) {
      try ArgumentParser.parse(
        ["--as", "a", "send", "--to", "b", "--tag", tag, "--subject", "s", "--body-file", "f"],
        environment: [:])
    }
  }

}
