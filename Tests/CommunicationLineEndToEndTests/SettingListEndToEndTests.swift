import Foundation
import Testing

/// `commline setting list` through the real `commline` and `commline-service` processes.
struct SettingListEndToEndTests {
  private func lines(_ text: String) -> [[String]] {
    text.split(separator: "\n").map {
      $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
    }
  }

  @Test func test_anAgent_seesItsFamilyValue_andNeverAnotherFamilys() async throws {
    let world = try await EndToEndWorld.make()
    let alice = try await world.enrol(family: "A", name: "alice")
    _ = try await world.asOwner(
      ["setting", "set", "health.threshold", "600", "--scope", "family", "--subject", "A"])
    _ = try await world.asOwner(
      ["setting", "set", "health.threshold", "777", "--scope", "family", "--subject", "B"])

    let list = try await world.run(["setting", "list"], token: alice.token)
    let get = try await world.run(["setting", "get", "health.threshold"], token: alice.token)

    #expect(list.status == 0, "the command succeeds: \(list.err)")
    let row = try #require(
      await lines(list.out).first { $0.first == "health.threshold" },
      "the key is listed: \(list.out)")
    #expect(row[1] == "600", "alice's family value: \(row)")
    #expect(row[2] == "family", "and its source: \(row)")
    #expect(row[1] == get.out.trimmingCharacters(in: .whitespacesAndNewlines), "list equals get")
    #expect(!list.out.contains("777"), "another family's value is not shown: \(list.out)")
    #expect(!list.out.contains("stored"), "an agent gets no stored rows: \(list.out)")
  }

  @Test func test_theOwner_seesTheStoredRowsOfEveryScope_inTextAndInJSON() async throws {
    let world = try await EndToEndWorld.make()
    _ = try await world.asOwner(["setting", "set", "health.threshold", "900"])
    _ = try await world.asOwner(
      ["setting", "set", "health.threshold", "777", "--scope", "family", "--subject", "B"])

    let text = try await world.asOwner(["setting", "list"])
    let json = try await world.asOwner(["setting", "list", "--json"])

    #expect(text.status == 0, "the command succeeds: \(text.err)")
    #expect(
      text.out.contains("stored\thealth.threshold\tfamily\tB\t777"), "family row: \(text.out)")
    #expect(text.out.contains("stored\thealth.threshold\tglobal\t\t900"), "global row: \(text.out)")
    let document = try #require(
      JSONSerialization.jsonObject(with: Data(json.out.utf8)) as? [String: Any], "one object")
    #expect(document["version"] as? Int == 1, "version")
    let settings = try #require(document["settings"] as? [[String: Any]], "the list")
    let threshold = try #require(settings.first { $0["key"] as? String == "health.threshold" })
    #expect((threshold["stored"] as? [[String: Any]])?.count == 2, "both rows are in the document")
  }

  @Test func test_theObserver_isRefusedWithOwnerRequired() async throws {
    let world = try await EndToEndWorld.make()
    let observer = try await world.issuedAsOwner(["observer", "issue"])

    let result = try await world.run(["setting", "list"], token: observer)

    #expect(result.status == 5, "the permission class: \(result.err)")
    #expect(result.out.isEmpty, "nothing on standard output: \(result.out)")
    #expect(result.err.contains("owner_required"), "the code is named: \(result.err)")
  }
}
