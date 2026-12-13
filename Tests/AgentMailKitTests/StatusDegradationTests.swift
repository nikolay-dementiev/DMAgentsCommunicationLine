import AgentMailKit
import AgentMailTestSupport
import Foundation
import Testing

@Suite struct StatusDegradationTests {
  private func status(_ family: RealFamily) async throws -> KitResult {
    let directory = try family.writeSettings()
    var dependencies = KitDependencies.live
    dependencies.terminal = ScriptedTerminal()
    return await KitMain.execute(
      tool: .status, arguments: ["--settings-dir", directory, "--json"] + patientChannels,
      environment: [:],
      dependencies: dependencies)
  }

  private func reasons(_ result: KitResult) throws -> [String] {
    let document = try #require(
      try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
      "JSON: \(result.stdout) \(result.stderr)")
    let degraded = document["degraded"] as? [[String: Any]] ?? []
    return degraded.map { "\($0["agent"] as? String ?? "-") \($0["reason"] as? String ?? "")" }
  }

  @Test(arguments: ["file", "dual"])
  func aCorruptLedgerIsReported(mode: String) async throws {
    let family = try await RealFamily()
    family.setModes(mode)
    if mode == "file" { family.removeCommline() }
    family.folder.write("state/bob/ledger.jsonl", "not a record\n")
    #expect(chmod(family.folder.file("state/bob"), 0o700) == 0, "private state folder")

    let result = try await status(family)

    #expect(result.status == 4, "degraded: \(result.stdout)")
    let said = try reasons(result)
    let named = said.filter { $0.hasPrefix("bob ledger") }
    #expect(named.count == 1, "bob's ledger is named once: \(said)")
  }

  @Test func anImpossibleEventTimeIsReported() async throws {
    let family = try await RealFamily()
    family.plantEvent(agent: "bob", atMs: Int.min, kind: "conflict", detail: "planted")

    let result = try await status(family)

    #expect(result.status == 4, "degraded: \(result.stdout)")
    let said = try reasons(result)
    #expect(said.contains { $0.hasPrefix("bob events") }, "bob's events are named: \(said)")
  }
}
