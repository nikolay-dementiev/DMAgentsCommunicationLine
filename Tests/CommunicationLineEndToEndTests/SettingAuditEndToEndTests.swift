import Foundation
import Testing

/// `commline setting audit` through the real `commline` and `commline-service` processes.
struct SettingAuditEndToEndTests {
  private func change(_ world: EndToEndWorld, _ value: Int, scope: [String] = []) throws {
    let result = try world.asOwner(["setting", "set", "health.threshold", String(value)] + scope)
    #expect(result.status == 0, "the change is applied: \(result.err)")
  }

  @Test func test_theOwner_readsTheTrailPageByPage_andAllAtOnce() throws {
    let world = try EndToEndWorld()
    try change(world, 900)
    try change(world, 600, scope: ["--scope", "family", "--subject", "A"])
    try change(world, 800)

    let first = try world.asOwner(["setting", "audit", "--limit", "2"])
    let all = try world.asOwner(["setting", "audit", "--all", "--limit", "1"])
    let filtered = try world.asOwner(["setting", "audit", "--key", "health.threshold", "--json"])

    #expect(first.status == 0, "the command succeeds: \(first.err)")
    let firstLines = first.out.split(separator: "\n")
    #expect(firstLines.count == 3, "two records and the cursor line: \(first.out)")
    #expect(firstLines.last?.hasPrefix("next: ") == true, "a cursor follows: \(first.out)")
    #expect(firstLines[0].contains("\towner\thealth.threshold\tglobal\t\t\t900"), "first change")
    #expect(firstLines[1].contains("\tfamily\tA\t\t600"), "the family change: \(first.out)")
    let allLines = all.out.split(separator: "\n")
    #expect(allLines.count == 3, "every record once, with no cursor line: \(all.out)")
    #expect(
      allLines[2].contains("\tglobal\t\t900\t800"), "the second global change names the old value")
    let document = try #require(
      JSONSerialization.jsonObject(with: Data(filtered.out.utf8)) as? [String: Any], "an object")
    #expect((document["records"] as? [[String: Any]])?.count == 3, "all three changes")
    #expect(document["next"] is NSNull, "next is null on the last page")
  }

  @Test func test_anAgent_andTheObserver_areRefused_andAnUnknownKeyIsNotFound() throws {
    let world = try EndToEndWorld()
    let alice = try world.enrol(family: "A", name: "alice")
    let observer = try world.issuedAsOwner(["observer", "issue"])

    let agent = try world.run(["setting", "audit"], token: alice.token)
    let watcher = try world.run(["setting", "audit"], token: observer)
    let unknown = try world.asOwner(["setting", "audit", "--key", "no.such"])

    #expect(agent.status == 5 && watcher.status == 5, "owner_required is class 5")
    #expect(agent.out.isEmpty && watcher.out.isEmpty, "nothing printed")
    #expect(unknown.status == 6, "unknown_key is class 6: \(unknown.err)")
    #expect(unknown.err.contains("unknown_key"), "named: \(unknown.err)")
  }
}
