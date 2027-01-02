import AgentMailApplication
import AgentMailCommlineChannel
import AgentMailHook
import AgentMailStack
import AgentMailTestSupport
import Foundation
import Testing

/// commline with one message waiting for `alice`.
private struct OneMessageCommline: ProcessRunner {
  func run(_ spec: ProcessSpec, timeout: Duration) async throws -> ProcessResult {
    let answer =
      spec.arguments.contains("whoami")
      ? #"{"name":"alice"}"#
      : #"{"entries":[{"id":"m1","mail_id":"1f0e7f7a-0000-4000-8000-000000000001","sender":"p2","subject":"hi"}]}"#
    return ProcessResult(
      status: 0, stdout: Data(answer.utf8), stderr: Data(), timedOut: false, truncated: false)
  }
}

/// A binding that names the program the session is told to use instead of `commline`.
struct HookAgentEntryTests {
  private func run(
    _ app: HookApp, _ arguments: [String], input: String = ""
  ) async -> (status: Int32, out: String, err: String) {
    let result = await app.run(
      arguments, environment: [:], input: { Data(input.utf8) }, commit: { true })
    return (
      result.status, String(decoding: result.output ?? Data(), as: UTF8.self),
      result.complaints.joined(separator: "\n")
    )
  }

  @Test func test_theWakeText_namesTheAgentEntryOfTheBinding() async throws {
    let world = try MailWorld()
    let app = HookApp(
      home: world.home, programs: "/abs/bin", runner: OneMessageCommline(),
      scriptTimeout: .seconds(hangGuard), channelTimeout: .seconds(hangGuard),
      personTimeout: .seconds(hangGuard))
    let config = world.folder.file("cfg/wake.json")
    let words = [
      "--name", "alice", "--store", "/abs/store", "--token-file", "/abs/key", "--commline",
      "/usr/bin/true", "--state-dir", world.stateDir,
    ]
    let bind = ["bind", "--config", config, "--client", "codex", "--folder", world.project]
    let stop = """
      {"hook_event_name":"Stop","session_id":"s1","cwd":"\(world.project)",\
      "transcript_path":"/t","stop_hook_active":false}
      """

    let first = await run(app, bind + words)
    // The same agent bound again with an entry takes the entry on.
    let second = await run(app, bind + words + ["--agent-entry", "/abs/link"])
    let woken = await run(app, ["stop", "--client", "codex", "--config", config], input: stop)

    #expect(first.status == 0, "bound: \(first.err)")
    #expect(second.status == 0, "bound again: \(second.err)")
    #expect(
      woken.out.contains("`/abs/link --store '/abs/store' --token-file '/abs/key' inbox`"),
      "the program is a bare word, or no rule matches it: \(woken.out) \(woken.err)")
    #expect(!woken.out.contains("/usr/bin/true"), "and commline is not: \(woken.out)")
    #expect(woken.out.contains("alone"), "with how to run it: \(woken.out)")
  }
}
