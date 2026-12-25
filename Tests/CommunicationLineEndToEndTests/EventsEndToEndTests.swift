import Foundation
import Testing

/// `commline events` through the real processes against a real service in a temporary store.
struct EventsEndToEndTests {
  private func lines(_ text: String) throws -> [[String: Any]] {
    try text.split(separator: "\n").map { line in
      try #require(
        JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
        "a JSON line: \(line)"
      )
    }
  }

  private func types(_ lines: [[String: Any]]) -> [String] {
    lines.compactMap { $0["type"] as? String }
  }

  /// Waits until the child has printed `count` lines or `seconds` passed.
  private func waitForLines(_ child: Child, count: Int, seconds: Double = 60) async -> [String] {
    await offPool {
      let deadline = Date().addingTimeInterval(seconds)
      while Date() < deadline {
        let printed = child.standardOutput.split(separator: "\n").map(String.init)
        if printed.count >= count { return printed }
        pause(milliseconds: 20)
      }
      return child.standardOutput.split(separator: "\n").map(String.init)
    }
  }

  @Test func test_theHistory_isMessagesAndAcknowledgementsInOrder_thenCaughtUp() async throws {
    let world = try await EndToEndWorld.make()
    let alice = try await world.enrol(family: "A", name: "alice")
    let bob = try await world.enrol(family: "A", name: "bob")
    let first = try await world.send(from: alice, to: bob, subject: "one")
    _ = try await world.send(from: alice, to: bob, subject: "two")
    let acknowledged = try await world.run(["acknowledge", first], token: bob.token)
    #expect(acknowledged.status == 0, "the first message is acknowledged: \(acknowledged.err)")

    let result = try await world.run(["events", "--json"], token: bob.token)

    #expect(result.status == 0, "the history ends with exit 0: \(result.err)")
    let printed = try lines(result.out)
    #expect(
      types(printed) == ["message", "message", "acknowledged", "caught_up"],
      "in the order things happened: \(result.out)")
    let positions = printed.compactMap { $0["position"] as? Int }
    #expect(positions == positions.sorted(), "positions only grow: \(positions)")
    #expect(printed.allSatisfy { $0["version"] as? Int == 1 }, "every line has version 1")
    #expect(
      printed.last?["position"] as? Int == positions.dropLast().last,
      "caught_up carries the last position")
    #expect(result.err.isEmpty, "nothing on standard error: \(result.err)")
  }

  @Test func test_after_startsBehindThePositionGiven_andAHigherOneIsRefused() async throws {
    let world = try await EndToEndWorld.make()
    let alice = try await world.enrol(family: "A", name: "alice")
    let bob = try await world.enrol(family: "A", name: "bob")
    _ = try await world.send(from: alice, to: bob, subject: "one")
    let all = try lines(try await world.run(["events", "--json"], token: bob.token).out)
    let last = try #require(all.last?["position"] as? Int, "a position")

    let none = try await world.run(["events", "--json", "--after", "\(last)"], token: bob.token)
    let refused = try await world.run(
      ["events", "--json", "--after", "\(last + 1)"], token: bob.token)

    #expect(types(try lines(none.out)) == ["caught_up"], "nothing is after the last: \(none.out)")
    #expect(refused.status == 7, "a position above the head is invalid input: \(refused.err)")
    #expect(refused.err.contains("position_unknown"), "the code is named: \(refused.err)")
    #expect(refused.out.isEmpty, "nothing on standard output: \(refused.out)")
  }

  @Test func test_withoutJSON_andWithAnOwnerToken_theCommandIsRefused() async throws {
    let world = try await EndToEndWorld.make()
    let bob = try await world.enrol(family: "A", name: "bob")

    let plain = try await world.run(["events"], token: bob.token)
    let owner = try await world.asOwner(["events", "--json"])

    #expect(plain.status == 2, "--json is required: \(plain.err)")
    #expect(owner.status != 0, "the owner reads no mail: \(owner.out)")
    #expect(owner.err.contains("agent_required"), "and is told why: \(owner.err)")
  }

  @Test func test_aCallerSeesOnlyTheMailItMayRead() async throws {
    let world = try await EndToEndWorld.make()
    let alice = try await world.enrol(family: "A", name: "alice")
    let bob = try await world.enrol(family: "A", name: "bob")
    let carol = try await world.enrol(family: "B", name: "carol")
    _ = try await world.send(from: alice, to: bob, subject: "private")

    let bobs = try await world.run(["events", "--json"], token: bob.token)
    let carols = try await world.run(["events", "--json"], token: carol.token)

    #expect(types(try lines(bobs.out)).first == "message", "the recipient sees it: \(bobs.out)")
    #expect(
      types(try lines(carols.out)) == ["caught_up"], "a stranger sees only that it is caught up")
    #expect(!carols.out.contains("private"), "and nothing of the mail: \(carols.out)")
  }

  @Test func test_follow_printsANewMessageAsItArrives_andEndsWith3WhenTheServiceGoes() async throws
  {
    let world = try await EndToEndWorld.make()
    let alice = try await world.enrol(family: "A", name: "alice")
    let bob = try await world.enrol(family: "A", name: "bob")
    let follower = try world.spawn(["events", "--json", "--follow"], token: bob.token)
    let caughtUp = await waitForLines(follower, count: 1)
    #expect(
      caughtUp.first?.contains("\"caught_up\"") == true, "the history ends first: \(caughtUp)")

    _ = try await world.send(from: alice, to: bob, subject: "live")
    let printed = await waitForLines(follower, count: 2)
    #expect(printed.count == 2, "the new message comes while the command runs: \(printed)")
    #expect(printed.last?.contains("\"message\"") == true, "as a message line: \(printed)")
    _ = await world.stopService()
    let status = await follower.waitForExit(seconds: 60)

    #expect(status == 3, "a follower ends with the unreachable status: \(follower.standardError)")
    #expect(
      follower.standardError.contains("service_unreachable"),
      "and says why on standard error: \(follower.standardError)")
  }

  @Test func test_aRunAfterARestart_continuesFromTheLastPosition() async throws {
    let world = try await EndToEndWorld.make()
    let alice = try await world.enrol(family: "A", name: "alice")
    let bob = try await world.enrol(family: "A", name: "bob")
    _ = try await world.send(from: alice, to: bob, subject: "before")
    let before = try lines(try await world.run(["events", "--json"], token: bob.token).out)
    let last = try #require(before.last?["position"] as? Int, "a position")
    _ = await world.stopService()
    try await world.startService()
    _ = try await world.send(from: alice, to: bob, subject: "after")

    let result = try await world.run(["events", "--json", "--after", "\(last)"], token: bob.token)

    #expect(
      types(try lines(result.out)) == ["message", "caught_up"],
      "only what came after, once: \(result.out)")
  }

  @Test func test_aFollowerPastTheLimit_isRefusedWith8() async throws {
    let world = try await EndToEndWorld.make()
    let bob = try await world.enrol(family: "A", name: "bob")
    let set = try await world.asOwner(["setting", "set", "limits.followers.principal", "1"])
    #expect(set.status == 0, "the limit is set: \(set.err)")
    let first = try world.spawn(["events", "--json", "--follow"], token: bob.token)
    _ = await waitForLines(first, count: 1)

    let second = try await world.run(["events", "--json", "--follow"], token: bob.token)

    #expect(second.status == 8, "the place is taken: \(second.err)")
    #expect(second.err.contains("too_many_followers"), "and the code says so: \(second.err)")
    #expect(second.out.isEmpty, "nothing was printed for a run that does not follow: \(second.out)")
    first.terminate()
    _ = await first.waitForExit(seconds: 60)
  }

  @Test func test_whenTheReaderOfThePipeIsGone_theFollowerEndsByItself() async throws {
    let world = try await EndToEndWorld.make()
    let bob = try await world.enrol(family: "A", name: "bob")
    let commline = try builtExecutable("commline")
    let script =
      "{ '\(commline.path)' --store '\(world.store.path)' --token-file '\(world.tokenFile(holding: bob.token))' "
      + "events --json --follow; echo \"follower $?\" >&2; } | head -n 1; echo finished"
    let shell = try Child(URL(fileURLWithPath: "/bin/sh"), ["-c", script])

    let status = await shell.waitForExit()

    #expect(status == 0, "the shell finished: \(shell.standardError)")
    // A follower that only fails on its next quiet line dies of the closed pipe and says another
    // status; 0 means it looked, found the reader gone and ended.
    #expect(
      shell.standardError.contains("follower 0\n"),
      "the follower ended by its own check: \(shell.standardError)")
    #expect(
      shell.standardOutput.hasSuffix("finished\n"),
      "head ended and so did the follower: \(shell.standardOutput)")
    if status == nil { shell.terminate() }
  }
}
