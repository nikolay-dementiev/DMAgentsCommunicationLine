import Foundation
import Testing

@Suite(.timeLimit(.minutes(10))) struct OwnerToolingEndToEndTests {
  @Test func test_theOwnerSeesWhoListens_andWhoHasMailThatNobodyIsWaitingFor() async throws {
    let world = try await EndToEndWorld.make()
    let alphaHead = try await world.enrol(family: "A", name: "alpha head", role: "head")
    let alphaAgent = try await world.enrol(family: "A", name: "alpha agent")
    let betaHead = try await world.enrol(family: "B", name: "beta head", role: "head")
    let betaAgent = try await world.enrol(family: "B", name: "beta agent")

    let waiter = try world.spawn(["wait", "--until-mail"], token: alphaAgent.token)
    defer { waiter.terminate() }
    try await world.waitUntilListening(alphaAgent)

    let listening = try await world.principalLines()
    #expect(
      listening[alphaAgent.id]?.last?.hasPrefix("listening since ") == true,
      "the agent with a parked waiter is listening")
    for other in [alphaHead, betaHead, betaAgent] {
      #expect(listening[other.id]?.last == "not listening", "\(other.id) has no waiter")
    }
    #expect(
      try await world.principalLines(family: "B").keys.sorted()
        == [betaAgent.id, betaHead.id].sorted(),
      "the family filter keeps only family B")

    _ = try await world.send(from: alphaHead, to: alphaAgent, subject: "wake up")

    #expect(await waiter.waitForExit() == 0, "the mail ended the waiter")
    #expect(
      waiter.standardOutput.trimmingCharacters(in: .newlines) == "mail", "it printed mail")
    let after = try await world.principalLines()
    #expect(after[alphaAgent.id]?.last == "not listening", "an ended waiter is not listening")
    #expect(after[alphaAgent.id]?.contains("pending 1") == true, "its mail is still pending")
    let health = try world.require(await world.asOwner(["health"]), "health").out
    #expect(
      health.contains("not listening with pending: 1\n"),
      "health names the deaf recipient: \(health)")
    let scoped = try world.require(await world.asOwner(["health", "--family", "B"]), "health B").out
    #expect(
      scoped.contains("not listening with pending: 0\n")
        && !scoped.contains("pending: \(alphaAgent.id)"),
      "family B has nothing pending and shows nothing of family A: \(scoped)")

    let inbox = try await world.inboxIDs(of: alphaAgent)
    try world.require(
      await world.run(["acknowledge", inbox[0]], token: alphaAgent.token), "acknowledge")

    let done = try await world.principalLines()
    #expect(done[alphaAgent.id]?.contains("pending 0") == true, "nothing is pending any more")
    let healthAfter = try world.require(await world.asOwner(["health"]), "health").out
    #expect(
      healthAfter.contains("not listening with pending: 0\n"), "and nobody is deaf to mail")
  }

  @Test func test_anAgentTokenCannotListThePrincipals() async throws {
    let world = try await EndToEndWorld.make()
    let agent = try await world.enrol(family: "A", name: "alpha agent")

    let result = try await world.run(["principal", "list"], token: agent.token)

    #expect(result.status == 5, "a valid token that is not the owner's is a permission failure")
  }

  @Test func test_aFamilyWithNoPrincipalExitsWithNotFound() async throws {
    let world = try await EndToEndWorld.make()

    let result = try await world.asOwner(["principal", "list", "--family", "Nobody"])

    #expect(result.status == 6, "exit status 6, not found")
    #expect(result.err.contains("no principal in family Nobody"), "the message names the family")
  }

  @Test func test_principalCreate_backtickInTheName_isRefusedWithTheInvalidInputStatus()
    async throws
  {
    let world = try await EndToEndWorld.make()

    let refused = try await world.asOwner(
      ["principal", "create", "--family", "ops", "--role", "agent", "--name", "a`b"])

    #expect(refused.status == 7, "invalid input is status 7: \(refused.status)")
    #expect(
      refused.err.contains(
        "invalid_name: name must not contain control, format or line separator characters, backticks, @ or $ (found `)"
      ),
      "the wire code and the rule are named: \(refused.err)")
    #expect(try await world.principalLines().isEmpty, "nothing was created")
  }
}
