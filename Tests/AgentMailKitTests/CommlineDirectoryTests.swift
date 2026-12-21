import AgentMailCommlineChannel
import AgentMailShared
import AgentMailApplication
import AgentMailDomain
import AgentMailKit
import AgentMailTestSupport
import Foundation
import Testing

@Suite struct CommlineDirectoryTests {
  private func channel(_ service: CommlineTestService, _ agent: CommlineTestService.Agent)
    -> AgentSettings.CommlineChannel
  {
    AgentSettings.CommlineChannel(
      binary: service.commlineBinary, store: service.store, principalID: agent.principalID,
      tokenFile: agent.tokenFile)
  }

  @Test func theObserverTokenListsThePrincipalsOfAFamily() async throws {
    let service = try await CommlineTestService.start()
    let alice = try await service.addAgent(family: "fam", name: "alice")
    let bob = try await service.addAgent(family: "fam", name: "bob")
    _ = try await service.addAgent(family: "other", name: "carol")
    try await service.disable(bob)
    let observer = try await service.issueObserverToken()
    let directory = ProcessCommlineDirectory(
      runner: FoundationProcessRunner(), timeout: .seconds(hangGuard))
    let list = try await directory.principals(
      family: "fam", channel: channel(service, alice), observerTokenFile: observer)
    #expect(list.map(\.name).sorted() == ["alice", "bob"], "only the family's principals")
    #expect(list.first { $0.name == "alice" }?.enabled == true, "alice is enabled")
    #expect(list.first { $0.name == "bob" }?.enabled == false, "bob is disabled")
    #expect(list.first { $0.name == "alice" }?.id == alice.principalID, "the id is carried")
  }

  @Test func anUnknownFamilyIsAnEmptyList() async throws {
    let service = try await CommlineTestService.start()
    let alice = try await service.addAgent(family: "fam", name: "alice")
    let observer = try await service.issueObserverToken()
    let directory = ProcessCommlineDirectory(
      runner: FoundationProcessRunner(), timeout: .seconds(hangGuard))
    let list = try await directory.principals(
      family: "ghosts", channel: channel(service, alice), observerTokenFile: observer)
    #expect(list.isEmpty, "a family without principals is not a failure of the directory")
  }

  @Test func aStoppedServiceIsAFailureWithAnActionableCode() async throws {
    let service = try await CommlineTestService.start()
    let alice = try await service.addAgent(family: "fam", name: "alice")
    let observer = try await service.issueObserverToken()
    await service.stop()
    let directory = ProcessCommlineDirectory(
      runner: FoundationProcessRunner(), timeout: .seconds(hangGuard))
    let failure = await #expect(throws: KitFailure.self, "no service, no answer") {
      _ = try await directory.principals(
        family: "fam", channel: channel(service, alice), observerTokenFile: observer)
    }
    #expect(failure?.code == "commline_unreachable", "the code names the cause")
  }

  @Test func theDirectoryUsesOnlyTheReadOnlyCommand() async throws {
    final class Spy: ProcessRunner, @unchecked Sendable {
      var specs: [ProcessSpec] = []
      func run(_ spec: ProcessSpec, timeout: Duration) async throws -> ProcessResult {
        specs.append(spec)
        return ProcessResult(
          status: 0, stdout: Data("[]".utf8), stderr: Data(), timedOut: false, truncated: false)
      }
    }
    let spy = Spy()
    let config = AgentSettings.CommlineChannel(
      binary: "/b/commline", store: "/s", principalID: "p", tokenFile: "/agent.token")
    _ = try await ProcessCommlineDirectory(runner: spy, timeout: .seconds(1)).principals(
      family: "fam", channel: config, observerTokenFile: "/obs.token")
    #expect(
      spy.specs.first?.arguments == [
        "--store", "/s", "--token-file", "/obs.token", "--json", "principal", "list", "--family",
        "fam",
      ], "exactly principal list for the family, with the observer token and not the agent's")
    #expect(spy.specs.first?.executable == "/b/commline", "the binary of the agent's channel")
  }

  @Test func aListWithoutAFamilyAsksForTheWholeStoreAndCarriesReachAndSession() async throws {
    final class Spy: ProcessRunner, @unchecked Sendable {
      var specs: [ProcessSpec] = []
      func run(_ spec: ProcessSpec, timeout: Duration) async throws -> ProcessResult {
        specs.append(spec)
        let answer = """
          [{"id":"p1","family":"f","role":null,"name":"alice","enabled":true,"pending":2,
            "listening_since_ms":null,"reach":"turn_end",
            "session":{"client":"codex","session_id":"secret","state":"open","turn":"busy",
                       "reported_at_ms":1234}},
           {"id":"p2","family":"g","role":"agent","name":"bob","enabled":true,"pending":0,
            "listening_since_ms":99,"reach":"wakes","session":null}]
          """
        return ProcessResult(
          status: 0, stdout: Data(answer.utf8), stderr: Data(), timedOut: false, truncated: false)
      }
    }
    let spy = Spy()
    let config = AgentSettings.CommlineChannel(
      binary: "/b/commline", store: "/s", principalID: "p", tokenFile: "/agent.token")

    let list = try await ProcessCommlineDirectory(runner: spy, timeout: .seconds(1)).principals(
      family: nil, channel: config, observerTokenFile: "/obs.token")

    #expect(
      spy.specs.first?.arguments == [
        "--store", "/s", "--token-file", "/obs.token", "--json", "principal", "list",
      ], "no --family: the observer token sees the whole store")
    #expect(list.map(\.reach) == ["turn_end", "wakes"], "the reach of each principal")
    #expect(list.first?.session?.client == "codex", "the client of the session")
    #expect(list.first?.session?.state == "open", "the state of the session")
    #expect(list.first?.session?.turn == "busy", "the turn of the session")
    #expect(list.first?.session?.reportedAtMs == 1234, "when it last reported")
    #expect(list.last?.session == nil, "no session reported")
  }
}
