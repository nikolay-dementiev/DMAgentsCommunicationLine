import CommunicationLineInstall
import Foundation
import Testing

/// What `commline events` shows of mail that was sent in the ways that are hard on a body, to
/// several recipients or to oneself, to readers with different rights at the same time, across a
/// restart, past a frame that is too small, and what a run gives back when its reader goes away.
struct EventsDeliveryEndToEndTests {
  /// Bytes that a body may carry: a leading byte order mark, CR line ends, trailing spaces, a tab,
  /// a NUL, text outside ASCII and no last line break.
  private static let hardBody =
    "\u{FEFF}first  \r\nsecond\t \r\n\u{0}third \u{17C}\u{F3}\u{142}\u{107} \u{2713} \u{1F600}\r\nlast, no break"

  /// Where the body that came back first differs from the one that was sent.
  private func difference(_ body: String) -> String {
    let sent = Array(Self.hardBody.unicodeScalars)
    let got = Array(body.unicodeScalars)
    let index = zip(sent, got).enumerated().first { $0.element.0 != $0.element.1 }?.offset
    return
      "sent \(sent.count) scalars, got \(got.count), first difference at \(index.map(String.init) ?? "the end")"
  }

  private func lines(_ text: String) throws -> [[String: Any]] {
    try text.split(separator: "\n").map { line in
      try #require(
        JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
        "a JSON line: \(line)"
      )
    }
  }

  private func messages(_ printed: [[String: Any]]) -> [[String: Any]] {
    printed.filter { $0["type"] as? String == "message" }
      .compactMap { $0["message"] as? [String: Any] }
  }

  /// The bodies of the message lines. `JSONSerialization` drops a byte order mark from a string, so
  /// the bodies are read with `JSONDecoder`, which keeps every scalar.
  private func bodies(_ text: String) throws -> [String] {
    struct Line: Decodable {
      struct Message: Decodable { let body: String }
      let type: String
      let message: Message?
    }
    return try text.split(separator: "\n").compactMap { line in
      let decoded = try JSONDecoder().decode(Line.self, from: Data(line.utf8))
      return decoded.type == "message" ? decoded.message?.body : nil
    }
  }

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

  @Test func test_aBody_reachesTheReaderByteForByte_throughCommlineSend() async throws {
    let world = try await EndToEndWorld.make()
    let alice = try await world.enrol(family: "A", name: "alice")
    let bob = try await world.enrol(family: "A", name: "bob")
    let folder = ShortFolder()
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    let bodyFile = folder.url.appendingPathComponent("body")
    try Data(Self.hardBody.utf8).write(to: bodyFile)

    let sent = try await world.run(
      ["send", "--to", bob.id, "--subject", "hard", "--body-file", bodyFile.path],
      token: alice.token)
    let read = try await world.run(["events", "--json"], token: bob.token)

    #expect(sent.status == 0, "the body is accepted: \(sent.err)")
    let body = try #require(try bodies(read.out).first, "a body: \(read.out)")
    #expect(
      Array(body.utf8) == Array(Self.hardBody.utf8),
      "the same bytes, none added or lost: \(difference(body))")
  }

  @Test func test_aBody_reachesTheReaderByteForByte_throughTheMailFacade() async throws {
    let user = try await OutsideUser.start(.commline)
    let sent = try await user.send("alice", to: "bob", subject: "hard", body: Self.hardBody)
    #expect(sent.status == 0, "the facade sends it: \(sent.err)")
    let layout = HostLayout(home: user.home)
    let bob = try #require(user.agents["bob"], "bob")

    let reader = try Child(
      layout.clientBinary,
      ["--store", layout.storeFolder.path, "--token-file", bob.tokenFile, "events", "--json"],
      environment: ["HOME": user.home.path, "PATH": "/usr/bin:/bin", "LC_ALL": "C"])
    let status = await reader.waitForExit(seconds: 60)

    #expect(status == 0, "the history is read: \(reader.standardError)")
    let body = try #require(
      try bodies(reader.standardOutput).first, "a body: \(reader.standardOutput)")
    #expect(
      Array(body.utf8) == Array(Self.hardBody.utf8),
      "the facade adds and cuts nothing: \(difference(body))")
  }

  @Test func test_aRecipientNamedTwice_andAMailToOneself_areOneEventEach() async throws {
    let world = try await EndToEndWorld.make()
    let alice = try await world.enrol(family: "A", name: "alice")
    let bob = try await world.enrol(family: "A", name: "bob")
    let twice = try await world.run(
      ["send", "--to", bob.id, "--to", bob.id, "--subject", "twice", "--body", "b"],
      token: alice.token)
    let myself = try await world.run(
      ["send", "--to", alice.id, "--subject", "myself", "--body", "b"], token: alice.token)
    #expect(twice.status == 0 && myself.status == 0, "both are sent: \(twice.err) \(myself.err)")

    let read = try await world.run(["events", "--json"], token: alice.token)

    let found = messages(try lines(read.out))
    #expect(found.count == 2, "one event for each message: \(read.out)")
    let recipients = found.first?["recipients"] as? [String] ?? []
    #expect(recipients == [bob.id], "a recipient named twice is stored once: \(recipients)")
    let selfRecipients = found.last?["recipients"] as? [String] ?? []
    #expect(selfRecipients == [alice.id], "the mail to oneself names the sender as its recipient")
    let acknowledged = try await world.run(
      ["acknowledge", try #require(found.last?["id"] as? String, "an id")], token: alice.token)
    #expect(acknowledged.status == 0, "the mail to oneself is acknowledged: \(acknowledged.err)")
    let after = try await world.run(["events", "--json", "--after", "2"], token: alice.token)
    #expect(
      (try lines(after.out)).compactMap { $0["type"] as? String } == ["acknowledged", "caught_up"],
      "one acknowledged line: \(after.out)")
  }

  @Test func test_twoFollowersWithDifferentRights_seeOnlyTheirOwnMail() async throws {
    let world = try await EndToEndWorld.make()
    let alice = try await world.enrol(family: "A", name: "alice")
    let bob = try await world.enrol(family: "A", name: "bob")
    let carol = try await world.enrol(family: "B", name: "carol")
    let dave = try await world.enrol(family: "B", name: "dave")
    _ = try await world.asOwner(["rule", "add", "A", "B"])
    let grant = try await world.asOwner(
      ["grant", "add", "--reader-principal", dave.id, "--target-family", "A"])
    #expect(grant.status == 0, "dave may read family A: \(grant.err)")
    let forBob = try world.spawn(["events", "--json", "--follow"], token: bob.token)
    let forCarol = try world.spawn(["events", "--json", "--follow"], token: carol.token)
    let forDave = try world.spawn(["events", "--json", "--follow"], token: dave.token)
    defer { for follower in [forBob, forCarol, forDave] { follower.terminate() } }
    for follower in [forBob, forCarol, forDave] { _ = await waitForLines(follower, count: 1) }

    _ = try await world.send(from: alice, to: bob, subject: "for bob")
    let bobLines = await waitForLines(forBob, count: 2)
    let daveLines = await waitForLines(forDave, count: 2)
    _ = try await world.send(from: alice, to: carol, subject: "for carol")
    let carolLines = await waitForLines(forCarol, count: 2)

    #expect(bobLines.last?.contains("for bob") == true, "the recipient sees it: \(bobLines)")
    #expect(daveLines.last?.contains("for bob") == true, "so does the reader with a grant")
    #expect(
      carolLines.count == 2 && carolLines.last?.contains("for carol") == true,
      "carol sees her own mail as her first mail line: \(carolLines)")
    #expect(
      !carolLines.joined().contains("for bob"), "the mail of bob never reaches her: \(carolLines)")
  }

  @Test func test_aFollowerCutByARestart_goesOnFromItsLastPosition() async throws {
    let world = try await EndToEndWorld.make()
    let alice = try await world.enrol(family: "A", name: "alice")
    let bob = try await world.enrol(family: "A", name: "bob")
    let follower = try world.spawn(["events", "--json", "--follow"], token: bob.token)
    _ = await waitForLines(follower, count: 1)
    _ = try await world.send(from: alice, to: bob, subject: "before")
    let before = await waitForLines(follower, count: 2)
    let last = try #require(
      try lines(before.joined(separator: "\n")).last?["position"] as? Int, "a position")

    _ = await world.stopService()
    let status = await follower.waitForExit(seconds: 60)
    try await world.startService()
    _ = try await world.send(from: alice, to: bob, subject: "after")
    let again = try world.spawn(
      ["events", "--json", "--follow", "--after", "\(last)"], token: bob.token)
    let printed = await waitForLines(again, count: 2)
    again.terminate()

    #expect(status == 3, "the cut follower ends with the unreachable status")
    let found = try lines(printed.joined(separator: "\n"))
    #expect(
      found.compactMap { $0["type"] as? String } == ["message", "caught_up"],
      "only what came after, once: \(printed)")
    #expect(
      (found.first?["message"] as? [String: Any])?["subject"] as? String == "after",
      "and it is the mail sent after the restart")
  }

  @Test func test_oneEventLargerThanTheFrame_isRefusedWithItsPositionAndTheSetting() async throws {
    let world = try await EndToEndWorld.make()
    let alice = try await world.enrol(family: "A", name: "alice")
    let bob = try await world.enrol(family: "A", name: "bob")
    _ = try await world.send(from: alice, to: bob, subject: "small")
    let folder = ShortFolder()
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    let bodyFile = folder.url.appendingPathComponent("body")
    try Data(String(repeating: "\u{0}", count: 262_144).utf8).write(to: bodyFile)
    let big = try await world.run(
      ["send", "--to", bob.id, "--subject", "big", "--body-file", bodyFile.path],
      token: alice.token)
    #expect(big.status == 0, "the largest body is stored with the default frame: \(big.err)")
    let set = try await world.asOwner(["setting", "set", "service.frame_max", "200000"])
    #expect(set.status == 0, "the frame is made smaller: \(set.err)")
    _ = await world.stopService()
    try await world.startService()

    let read = try await world.run(["events", "--json"], token: bob.token)

    #expect(read.status == 8, "a protocol error, not an internal one: \(read.err)")
    #expect(read.err.contains("frame_too_large"), "named by its code: \(read.err)")
    #expect(read.err.contains("position 2"), "the position of the event: \(read.err)")
    #expect(read.err.contains("service.frame_max"), "and the setting to raise: \(read.err)")
    #expect(
      (try lines(read.out)).compactMap { $0["type"] as? String } == ["message"],
      "the small event before it was printed: \(read.out)")
  }

  @Test func test_whenTheReaderOfThePipeIsGone_thePlaceIsGivenBackAtOnce() async throws {
    let world = try await EndToEndWorld.make()
    let alice = try await world.enrol(family: "A", name: "alice")
    let bob = try await world.enrol(family: "A", name: "bob")
    let set = try await world.asOwner(["setting", "set", "limits.followers.principal", "1"])
    #expect(set.status == 0, "one place for each principal: \(set.err)")
    let commline = try builtExecutable("commline")
    let script =
      "{ '\(commline.path)' --store '\(world.store.path)' --token-file '\(world.tokenFile(holding: bob.token))' "
      + "events --json --follow; echo \"follower $?\" >&2; } | head -n 2; echo finished"
    let shell = try Child(URL(fileURLWithPath: "/bin/sh"), ["-c", script])
    // The run holds its place once it is parked: bob then counts as listening.
    for _ in 0..<600 {
      let who = try await world.run(["whoami"], token: bob.token)
      if who.out.contains("listening: since") { break }
      await offPool { pause(milliseconds: 50) }
    }
    _ = try await world.send(from: alice, to: bob, subject: "wakes the run")
    let status = await shell.waitForExit()
    #expect(status == 0, "the shell finished: \(shell.standardOutput)")
    // Only a follower that ends by its own check gives the place back; one that dies writing into
    // the closed pipe does not.
    #expect(
      shell.standardError.contains("follower 0\n"),
      "the first follower ended by its own check: \(shell.standardError)")

    let second = try world.spawn(["events", "--json", "--follow"], token: bob.token)
    let printed = await waitForLines(second, count: 1)
    let refused = second.isRunning ? nil : await second.waitForExit()
    second.terminate()

    #expect(refused == nil, "the second follower was not refused with too_many_followers")
    #expect(
      printed.first?.contains("\"message\"") == true,
      "it starts from the beginning and shows the mail: \(printed)")
  }
}
