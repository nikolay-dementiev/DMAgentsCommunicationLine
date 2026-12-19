import AgentMailKit
import AgentMailTestSupport
import Foundation
import Testing

/// The kit reports on mail; it never changes what an agent's mail looks like.
@Suite struct KitReadOnlyTests {
  /// Bob has handled the message according to the ledger, while the commline copy still waits:
  /// the state in which a facade would acknowledge it and move the cursor.
  private func familyWithAHandledWaitingCopy() async throws -> RealFamily {
    let family = try await RealFamily()
    try await family.send(RealFamily.id1)
    try FileManager.default.createDirectory(
      atPath: family.folder.file("state/bob"), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    family.folder.write(
      "state/bob/ledger.jsonl", "{\"at_ms\":1,\"key\":\"mid:\(RealFamily.id1)\",\"v\":1}\n")
    return family
  }

  private func run(
    _ tool: KitTool, _ arguments: [String], _ family: RealFamily, answers: [String] = []
  ) async throws -> KitResult {
    let directory = try family.writeSettings()
    var dependencies = KitDependencies.live
    dependencies.terminal = ScriptedTerminal(answers: answers)
    return await KitMain.execute(
      tool: tool, arguments: arguments + ["--settings-dir", directory] + patientChannels,
      environment: [:],
      dependencies: dependencies)
  }

  private func expectUntouched(_ family: RealFamily) async throws {
    let inbox = try await family.service.run(["inbox"], as: family.bob).stdout
    #expect(inbox.contains(RealFamily.id1), "the commline copy still waits: \(inbox)")
    #expect(family.folder.read("box/BETA.seen") == nil, "the file cursor was not written")
  }

  @Test func statusAcknowledgesNothingAndCreatesNoWaiterLock() async throws {
    let family = try await familyWithAHandledWaitingCopy()

    let result = try await run(.status, ["--json"], family)

    #expect(result.status == 0, "clean: \(result.stdout) \(result.stderr)")
    try await expectUntouched(family)
    for agent in ["alice", "bob"] {
      let lock = family.folder.file("state/\(agent)/waiter.lock")
      #expect(!FileManager.default.fileExists(atPath: lock), "no lock is made for \(agent)")
    }
  }

  @Test func aDeclinedFlipHasChangedNothing() async throws {
    let family = try await familyWithAHandledWaitingCopy()
    family.setModes("file")
    family.markFacades()

    let result = try await run(.flip, ["bob", "dual"], family, answers: ["n"])

    #expect(result.stderr.contains("declined"), "asked, then declined: \(result.stderr)")
    try await expectUntouched(family)
  }

  @Test func aRefusedRetirementHasChangedNothing() async throws {
    let family = try await familyWithAHandledWaitingCopy()

    let result = try await run(.retire, ["fam"], family, answers: ["fam"])

    #expect(result.status == 3, "refused: \(result.stdout) \(result.stderr)")
    try await expectUntouched(family)
  }
}
