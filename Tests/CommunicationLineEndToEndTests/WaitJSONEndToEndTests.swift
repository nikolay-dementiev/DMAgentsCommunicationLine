import Foundation
import Testing

/// `wait --until-mail --json` with the built binary against a real service in a temporary store.
struct WaitJSONEndToEndTests {
  @Test func test_pendingMail_endsTheWaitWithTheWaitDocument() async throws {
    let world = try await EndToEndWorld.make()
    let sender = try await world.enrol(family: "A", name: "sender")
    let reader = try await world.enrol(family: "A", name: "reader")
    _ = try await world.send(from: sender, to: reader, subject: "pending")

    let result = try await world.run(["wait", "--until-mail", "--json"], token: reader.token)

    #expect(result.status == 0, "mail is pending, so the wait ends: \(result.err)")
    #expect(
      result.out == "{\"outcome\":\"mail\",\"version\":1}",
      "the wait document of the service, nothing else: \(result.out)")
    #expect(result.err.isEmpty, "nothing on standard error: \(result.err)")
  }

  @Test func test_aMissingStoreFolder_isOneErrorDocumentWithTheNotInstalledStatus() async throws {
    let world = try await EndToEndWorld.make()
    let reader = try await world.enrol(family: "A", name: "reader")
    #expect(await world.stopService() != nil, "the service stopped")
    try FileManager.default.removeItem(atPath: world.store.path)

    let result = try await world.run(["wait", "--until-mail", "--json"], token: reader.token)

    #expect(result.status == 11, "not installed here: \(result.err)")
    #expect(result.out.isEmpty, "nothing on standard output: \(result.out)")
    let document = try JSONSerialization.jsonObject(with: Data(result.err.utf8)) as? [String: Any]
    let error = document?["error"] as? [String: Any]
    #expect(document?.count == 1, "one key: \(result.err)")
    #expect(error?["code"] as? String == "not_installed", "its code: \(result.err)")
    #expect(
      (error?["message"] as? String)?.contains(world.store.path) == true,
      "the message names the folder: \(result.err)")
    #expect(
      result.err.split(separator: "\n").count == 1,
      "exactly one line, no retry notice: \(result.err)")
  }
}
