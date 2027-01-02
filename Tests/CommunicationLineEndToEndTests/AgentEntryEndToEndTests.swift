import Darwin
import Foundation
import Testing

/// The `commline-agent` program, as a sandbox rule lets an agent run it, against a real service.
struct AgentEntryEndToEndTests {
  /// Puts a key where the keys of agents lie.
  private func filed(_ token: String, as name: String, in world: EndToEndWorld) throws -> String {
    let folder = world.store.path + "/agents"
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    let path = folder + "/" + name + ".token"
    try Data((token + "\n").utf8).write(to: URL(fileURLWithPath: path))
    #expect(chmod(path, 0o600) == 0, "the key of \(name) is private")
    return path
  }

  private func entry(
    _ world: EndToEndWorld, key: String, _ arguments: [String]
  ) async throws -> (status: Int32, out: String, err: String) {
    let child = try Child(
      try builtExecutable("commline-agent"),
      ["--store", world.store.path, "--token-file", key] + arguments)
    let status = try #require(await child.waitForExit(), "\(arguments) ends")
    return (status, child.standardOutput, child.standardError)
  }

  @Test func test_anAgent_receivesReadsAcknowledgesAndAnswers() async throws {
    let world = try await EndToEndWorld.make()
    let alice = try await world.enrol(family: "A", name: "alice")
    let bob = try await world.enrol(family: "A", name: "bob")
    let key = try filed(bob.token, as: "bob", in: world)
    let message = try await world.send(from: alice, to: bob, subject: "hello")

    let waited = try await entry(world, key: key, ["wait", "--until-mail"])
    let listed = try await entry(world, key: key, ["inbox"])
    let read = try await entry(world, key: key, ["read", message])
    let acknowledged = try await entry(world, key: key, ["acknowledge", message])
    let answered = try await entry(
      world, key: key, ["send", "--to", alice.id, "--subject", "reply-7f3a", "--body", "done"])
    let aliceInbox = try await world.run(["inbox"], token: alice.token)

    #expect(waited.status == 0, "mail waits: \(waited.err)")
    #expect(listed.status == 0, "the inbox is listed: \(listed.err)")
    #expect(listed.out.contains("hello"), "the inbox lists it: \(listed.out)\(listed.err)")
    #expect(read.status == 0, "it is read: \(read.err)")
    #expect(read.out.contains("hello"), "with its subject: \(read.out)")
    #expect(acknowledged.status == 0, "it is acknowledged: \(acknowledged.err)")
    #expect(answered.status == 0, "the answer is sent: \(answered.err)")
    #expect(aliceInbox.out.contains("reply-7f3a"), "alice has the answer: \(aliceInbox.out)")
  }

  @Test func test_theOwnerKey_isRefusedAlsoAmongTheKeysOfAgents() async throws {
    let world = try await EndToEndWorld.make()
    let key = try filed(world.ownerTokenValue, as: "borrowed", in: world)

    let refused = try await entry(world, key: key, ["whoami"])

    #expect(refused.status == 10, "the owner key is refused: \(refused.err)")
    #expect(refused.out.isEmpty, "and nothing is shown: \(refused.out)")
  }
}
