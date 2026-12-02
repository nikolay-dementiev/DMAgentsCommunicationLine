import Foundation
import Testing

/// `commline whoami` through the real `commline` and `commline-service` processes.
struct WhoAmIEndToEndTests {
  @Test func test_aPrincipal_seesItselfItsPendingMailAndItsRights() throws {
    let world = try EndToEndWorld()
    let alice = try world.enrol(family: "A", name: "alice")
    let bob = try world.enrol(family: "A", name: "bob")
    _ = try world.send(from: alice, to: bob, subject: "hello")

    let text = try world.run(["whoami"], token: bob.token)
    let json = try world.run(["whoami", "--json"], token: bob.token)

    #expect(text.status == 0, "the command succeeds: \(text.err)")
    #expect(text.out.contains("kind: principal\nid: \(bob.id)\nfamily: A\n"), "who: \(text.out)")
    #expect(text.out.contains("pending: 1\n"), "the message waiting for bob: \(text.out)")
    #expect(text.out.contains("listening: no\n"), "bob waits for nothing: \(text.out)")
    #expect(text.out.hasSuffix("send to: A"), "its own family: \(text.out)")
    let document = try #require(
      JSONSerialization.jsonObject(with: Data(json.out.utf8)) as? [String: Any],
      "one object: \(json.out)")
    #expect(document["principal_id"] as? String == bob.id, "the id in the document")
    #expect(document["pending"] as? Int == 1, "the pending count in the document")
  }

  @Test func test_theOwnerToken_getsKindAndOperationsOnly() throws {
    let world = try EndToEndWorld()

    let owner = try world.asOwner(["whoami", "--json"])

    #expect(owner.status == 0, "the command succeeds: \(owner.err)")
    let document = try #require(
      JSONSerialization.jsonObject(with: Data(owner.out.utf8)) as? [String: Any],
      "one object: \(owner.out)")
    #expect(document["kind"] as? String == "owner", "the kind")
    #expect(document["principal_id"] is NSNull, "no principal id for the owner")
    #expect(document["pending"] is NSNull, "no pending count for the owner")
  }

  @Test func test_anObserverToken_isKnownAsAnObserver() throws {
    let world = try EndToEndWorld()
    let observer = try world.issuedAsOwner(["observer", "issue"])

    let result = try world.run(["whoami"], token: observer)

    #expect(result.status == 0, "the command succeeds: \(result.err)")
    #expect(
      result.out.hasPrefix("kind: observer\noperations: health, principal.list, whoami"),
      "the observer lists its three operations: \(result.out)")
  }

  @Test func test_anUnknownToken_isRefused_withNothingOnStandardOutput() throws {
    let world = try EndToEndWorld()

    let result = try world.run(["whoami"], token: "not-a-token")

    #expect(result.status != 0, "a refusal is not success")
    #expect(result.out.isEmpty, "nothing on standard output: \(result.out)")
    #expect(result.err.contains("unknown_token"), "the code is named: \(result.err)")
  }
}
