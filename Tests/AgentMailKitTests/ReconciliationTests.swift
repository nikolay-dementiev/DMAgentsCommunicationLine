import AgentMailAdapters
import AgentMailApplication
import AgentMailDomain
import AgentMailKit
import AgentMailTestSupport
import Foundation
import Testing

@Suite struct ReconciliationTests {
  @Test func aDualMessageOnBothChannelsIsClean() async throws {
    let family = try await RealFamily()
    try await family.send(RealFamily.id1)
    let report = await family.reconcile()
    #expect(report.findings.isEmpty, "both copies exist: \(report.findings)")
    #expect(report.degraded.isEmpty, "nothing degraded: \(report.degraded)")
  }

  @Test func aPlantedMissingCommlineCopyOfADualMessageIsFlagged() async throws {
    let family = try await RealFamily()
    try await family.send(RealFamily.id1)
    try await family.send(RealFamily.id2, commline: false)
    let report = await family.reconcile()
    #expect(report.findings.count == 1, "exactly the damaged message: \(report.findings)")
    #expect(report.findings.first?.kind == "missing_commline_copy", "the kind")
    #expect(report.findings.first?.mailID == RealFamily.id2, "the Mail-Id")
    #expect(report.findings.first?.agent == "bob", "the recipient whose copy is missing")
  }

  @Test func aCommlineCopyThatTheRecipientAlreadyHandledIsNotMissing() async throws {
    let family = try await RealFamily()
    try await family.send(RealFamily.id1)
    let ack = try await family.service.run(["acknowledge", try pendingID(family)], as: family.bob)
    #expect(ack.status == 0, "acknowledged on commline: \(ack.stderr)")
    // The copy is gone from commline; the recipient's ledger still says it was handled.
    try JSONLLedger(
      path: "\(family.folder.path)/state/bob/ledger.jsonl",
      lockPath: "\(family.folder.path)/state/bob/ledger.lock"
    ).markHandled(ItemKey(mailID: RealFamily.id1))
    let report = await family.reconcile()
    #expect(report.findings.isEmpty, "handled mail is not a finding: \(report.findings)")
  }

  @Test func theSameMessageWithNoLedgerEntryAndNoCopyIsFlagged() async throws {
    let family = try await RealFamily()
    try await family.send(RealFamily.id1)
    _ = try await family.service.run(["acknowledge", try pendingID(family)], as: family.bob)
    let report = await family.reconcile()
    #expect(
      report.findings.map(\.kind) == ["missing_commline_copy"],
      "an acknowledged copy without a handled record is suspect: \(report.findings)")
  }

  @Test func aFileOnlyOrCommlineOnlyRouteIsNotAFinding() async throws {
    let family = try await RealFamily()
    try await family.send(RealFamily.id1, route: .file, commline: false)
    try await family.send(RealFamily.id2, route: .commline, file: false)
    let report = await family.reconcile()
    #expect(report.findings.isEmpty, "one channel is correct for those routes: \(report.findings)")
  }

  @Test func aMissingFileCopyIsFlaggedOnlyWhenTheSendersOutboxSaidDual() async throws {
    let family = try await RealFamily()
    try await family.send(RealFamily.id1, file: false)
    #expect(await family.reconcile().findings.isEmpty, "no outbox record: no claim")
    try JSONOutbox(directory: "\(family.folder.path)/state/alice/outbox").save(
      OutboxRecord(
        mailID: RealFamily.id1, to: "bob", tag: "INFO", subject: "S", body: "B", route: .dual,
        results: ["file": .pending, "commline": .delivered], createdMs: 1))
    let report = await family.reconcile()
    #expect(report.findings.map(\.kind) == ["missing_file_copy"], "flagged: \(report.findings)")
    #expect(report.findings.first?.mailID == RealFamily.id1, "the Mail-Id")
  }

  @Test func aStoppedServiceDegradesTheRecipientAndHidesNoMail() async throws {
    let family = try await RealFamily()
    try await family.send(RealFamily.id1)
    await family.service.stop()
    let report = await family.reconcile()
    #expect(report.findings.isEmpty, "nothing can be said about a channel that does not answer")
    #expect(report.degraded.map(\.agent).contains("bob"), "the recipient is listed as degraded")
  }

  private func pendingID(_ family: RealFamily) async throws -> String {
    let inbox = try await family.service.run(["inbox", "--json"], as: family.bob)
    let object = try JSONSerialization.jsonObject(with: Data(inbox.stdout.utf8))
    let items = (object as? [String: Any])?["entries"] as? [[String: Any]] ?? []
    return try #require(items.first?["id"] as? String, "a pending message: \(inbox.stdout)")
  }

  @Test func aMailboxThatDoesNotExistIsReportedAsDegradedNotSkipped() async throws {
    let family = try await RealFamily()
    try FileManager.default.removeItem(atPath: family.folder.file("box/MAILBOX.md"))
    let report = await family.reconcile()
    #expect(
      report.degraded.contains { $0.agent == "mailbox" && $0.reason.contains("MAILBOX.md") },
      "the missing mailbox is named: \(report.degraded)")
  }
}
