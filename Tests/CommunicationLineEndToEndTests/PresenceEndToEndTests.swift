import Foundation
import Testing

/// `presence report` and `wait --watch` with the built binaries against a real service.
struct PresenceEndToEndTests {
  private func listed(_ world: EndToEndWorld, _ name: String) async throws -> [String: Any] {
    let result = try await world.asOwner(["principal", "list", "--json"])
    let entries = try JSONSerialization.jsonObject(with: Data(result.out.utf8)) as? [[String: Any]]
    return try #require(entries?.first { $0["name"] as? String == name }, "\(result.out)")
  }

  @Test func test_aSession_isOpenWhileItsProcessRuns_andEndedOnceItIsKilled() async throws {
    let world = try await EndToEndWorld.make()
    let agent = try await world.enrol(family: "A", name: "reader")
    let session = try Child(URL(fileURLWithPath: "/bin/sleep"), ["60"])
    defer { session.terminate() }

    let report = try await world.run(
      [
        "presence", "report", "--client", "some-client", "--coverage", "turn_end",
        "--session-id", "s1", "--state", "open", "--turn", "busy", "--client-pid",
        "\(session.identifier)",
      ], token: agent.token)
    let open = try await listed(world, "reader")
    session.terminate()
    #expect(await session.waitForExit(seconds: 30) != nil, "the client process is gone")
    let ended = try await listed(world, "reader")

    #expect(report.status == 0 && report.out == "ok", "\(report.err)")
    #expect(open["reach"] as? String == "turn_end", "mid-turn")
    #expect((open["session"] as? [String: Any])?["state"] as? String == "open", "running")
    #expect(ended["reach"] as? String == "none", "nothing reaches a gone session")
    #expect((ended["session"] as? [String: Any])?["state"] as? String == "ended", "gone")
  }

  @Test func test_aWatch_isShownAsWatching_notAsListening_andEndsOnMail() async throws {
    let world = try await EndToEndWorld.make()
    let sender = try await world.enrol(family: "A", name: "sender")
    let reader = try await world.enrol(family: "A", name: "reader")
    let watch = try world.spawn(["wait", "--watch", "--timeout", "60"], token: reader.token)
    defer { watch.terminate() }

    var parked = try await listed(world, "reader")
    let deadline = Date().addingTimeInterval(30)
    while parked["watched_since_ms"] is NSNull, Date() < deadline {
      try await Task.sleep(for: .milliseconds(20))
      parked = try await listed(world, "reader")
    }
    _ = try await world.send(from: sender, to: reader, subject: "s")

    #expect(parked["watched_since_ms"] is Int, "watched: \(parked)")
    #expect(parked["listening_since_ms"] is NSNull, "not listening")
    #expect(await watch.waitForExit(seconds: 30) == 0, "mail ends it: \(watch.standardError)")
    #expect(watch.standardOutput == "mail\n", "as any wait")
  }
}
