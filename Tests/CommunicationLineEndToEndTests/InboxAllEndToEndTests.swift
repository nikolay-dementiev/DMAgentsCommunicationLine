import Foundation
import Testing

/// `commline inbox --all` through the real processes, with a page size of two.
struct InboxAllEndToEndTests {
  @Test func test_all_listsEveryMessage_acrossPages_whereThePlainInboxStopsAtOnePage() throws {
    let world = try EndToEndWorld()
    let alice = try world.enrol(family: "A", name: "alice")
    let bob = try world.enrol(family: "A", name: "bob")
    let set = try world.asOwner(["setting", "set", "messaging.page_size", "2"])
    #expect(set.status == 0, "the page size is set: \(set.err)")
    for index in 0..<5 { _ = try world.send(from: alice, to: bob, subject: "m\(index)") }

    let plain = try world.run(["inbox"], token: bob.token)
    let all = try world.run(["inbox", "--all"], token: bob.token)
    let json = try world.run(["inbox", "--all", "--json"], token: bob.token)

    #expect(plain.out.contains("next: "), "the plain inbox is one page with a cursor: \(plain.out)")
    #expect(all.status == 0, "--all succeeds: \(all.err)")
    #expect(all.out.split(separator: "\n").count == 5, "all five messages: \(all.out)")
    #expect(!all.out.contains("next:"), "no cursor line: \(all.out)")
    let document = try #require(
      JSONSerialization.jsonObject(with: Data(json.out.utf8)) as? [String: Any],
      "one object: \(json.out)")
    #expect((document["entries"] as? [Any])?.count == 5, "five entries in the document")
    #expect(document["next"] is NSNull, "no cursor in the document")
  }
}
