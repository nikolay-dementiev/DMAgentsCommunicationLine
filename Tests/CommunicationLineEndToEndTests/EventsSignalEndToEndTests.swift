import Darwin
import Foundation
import Testing

/// A `commline events --follow` that a signal stops gives its place back and ends by that signal.
struct EventsSignalEndToEndTests {
  private func waitForLines(_ child: Child, count: Int) async -> Int {
    await offPool {
      let deadline = Date().addingTimeInterval(60)
      while Date() < deadline, child.isRunning,
        child.standardOutput.split(separator: "\n").count < count
      {
        pause(milliseconds: 20)
      }
      return child.standardOutput.split(separator: "\n").count
    }
  }

  @Test(arguments: [SIGTERM, SIGINT, SIGHUP])
  func test_twoRunsStoppedByASignal_leaveRoomAtOnce(number: Int32) async throws {
    let world = try await EndToEndWorld.make()
    let alice = try await world.enrol(family: "A", name: "alice")
    let bob = try await world.enrol(family: "A", name: "bob")

    // Two places are the default limit of one agent: the third and fourth run fit only when the
    // first two gave theirs back.
    for round in ["first", "second"] {
      var followers: [Child] = []
      defer { for follower in followers where follower.isRunning { follower.terminate() } }
      for _ in 0..<2 {
        followers.append(try world.spawn(["events", "--json", "--follow"], token: bob.token))
      }
      let before = round == "first" ? 0 : 1
      for follower in followers { _ = await waitForLines(follower, count: before + 1) }
      // A mail printed after `caught_up` comes from a request of the run, so its place is taken.
      _ = try await world.send(from: alice, to: bob, subject: round)

      for follower in followers {
        let printed = await waitForLines(follower, count: before + 2)
        #expect(printed >= before + 2, "\(round) run is admitted: \(follower.standardError)")
        kill(follower.identifier, number)
      }
      for follower in followers {
        let status = await follower.waitForExit(seconds: 60)
        #expect(status == number, "\(round): \(follower.standardError)")
        #expect(
          follower.process.terminationReason == .uncaughtSignal, "ended by the signal, as before")
      }
    }
  }

  @Test func test_aServiceThatDoesNotAnswer_doesNotHoldTheEnding() async throws {
    let world = try await EndToEndWorld.make()
    let alice = try await world.enrol(family: "A", name: "alice")
    let bob = try await world.enrol(family: "A", name: "bob")
    let follower = try world.spawn(["events", "--json", "--follow"], token: bob.token)
    defer { if follower.isRunning { kill(follower.identifier, SIGKILL) } }
    _ = await waitForLines(follower, count: 1)
    _ = try await world.send(from: alice, to: bob, subject: "parked")
    _ = await waitForLines(follower, count: 2)

    world.signalService(SIGSTOP)
    defer { world.signalService(SIGCONT) }
    kill(follower.identifier, SIGTERM)
    let status = await follower.waitForExit(seconds: 30)

    #expect(status == SIGTERM, "\(follower.standardError)")
    #expect(follower.process.terminationReason == .uncaughtSignal, "ended by the signal")
  }
}
