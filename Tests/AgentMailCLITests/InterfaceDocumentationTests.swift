import AgentMailApplication
import AgentMailCLI
import AgentMailDomain
import Foundation
import Testing

private let id1 = "11111111-1111-4111-8111-111111111111"

/// The field tables of docs/agent-mail/interface.md and the documents the renderers print must name the same
/// top-level fields, so the documentation cannot drift from the contract.
@Suite struct InterfaceDocumentationTests {
  private func documentedFields(file: String = #filePath) throws -> [String: Set<String>] {
    var url = URL(fileURLWithPath: file)
    for _ in 0..<3 { url.deleteLastPathComponent() }
    let text = try String(
      contentsOf: url.appendingPathComponent("docs/agent-mail/interface.md"), encoding: .utf8)
    var tables: [String: Set<String>] = [:]
    var section: String?
    var inTable = false
    for line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
      if line.hasPrefix("### ") {
        section = String(line.dropFirst(4))
        inTable = false
      } else if line.hasPrefix("| Field |"), let section, tables[section] == nil {
        inTable = true
        tables[section] = []
      } else if inTable, line.hasPrefix("| `"), let section {
        let name = line.dropFirst(3).prefix { $0 != "`" }
        tables[section]?.insert(String(name))
      } else if inTable, !line.hasPrefix("|") {
        inTable = false
      }
    }
    return tables
  }

  private func fields(_ output: String) throws -> Set<String> {
    let object = try #require(
      try JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any],
      "a JSON object")
    return Set(object.keys).subtracting(["version"])
  }

  private func copy(_ channel: ChannelID) -> ChannelCopy {
    ChannelCopy(
      channel: channel, key: ItemKey(mailID: id1), reference: "r", from: "alice",
      fromResolved: true, tag: "INFO", subject: "Hello", receivedMs: 1, body: "b", parsed: true)
  }

  @Test func everyDocumentedTableMatchesTheRenderedDocument() throws {
    let documented = try documentedFields()
    let item = MergedItem(key: ItemKey(mailID: id1), copies: [copy(.file)], conflict: false)
    let rendered: [String: String] = [
      "send": Renderers.send(
        mailID: id1, to: "bob", route: .dual,
        report: SendReport(results: [
          ChannelResult(channel: .file, role: .route, outcome: .delivered)
        ]), json: true
      ).stdout,
      "inbox": Renderers.inbox(
        InboxReport(items: [item], degraded: [], unreachable: false), json: true
      ).stdout,
      "read": Renderers.read(ReadReport(item: item, degraded: []), json: true).stdout,
      "ack": Renderers.ack(
        AckReport(
          key: ItemKey(mailID: id1), alreadyHandled: false, acknowledged: [.file], degraded: []),
        json: true
      ).stdout,
      "status": Renderers.status(
        StatusView(
          agent: "alice", family: "fam", mode: .dual, settingsSource: "script",
          fallbackReason: nil, channels: [], waiterRunning: false, ledgerUnreadableLines: 0,
          degraded: []), json: true
      ).stdout,
      "wait": Renderers.wait(.mail(item), agent: "alice", json: true).stdout,
    ]
    for (name, output) in rendered.sorted(by: { $0.key < $1.key }) {
      #expect(
        documented[name] == (try fields(output)),
        "docs/agent-mail/interface.md table of \(name) matches the rendered fields")
    }
    #expect(documented.keys.contains("degraded entries") == false, "no table for a plain list")
  }
}
