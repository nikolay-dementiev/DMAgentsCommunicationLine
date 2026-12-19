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

  @Test func anotherSendersEntryDoesNotHideAMissingFileCopy() async throws {
    let family = try await RealFamily()
    try await family.send(RealFamily.id1)
    // bob uses the same Mail-Id towards alice, and only the commline copy arrives.
    try await family.sendBack(RealFamily.id1)
    try JSONOutbox(directory: "\(family.folder.path)/state/bob/outbox").save(
      OutboxRecord(
        mailID: RealFamily.id1, to: "alice", tag: "INFO", subject: "S", body: "B", route: .dual,
        results: ["file": .pending, "commline": .delivered], createdMs: 1))

    let report = await family.reconcile()

    #expect(report.findings.map(\.kind) == ["missing_file_copy"], "flagged: \(report.findings)")
    #expect(report.findings.first?.agent == "alice", "the recipient of bob's message")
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

  // MARK: - Failures are reported, never skipped

  private struct NoView: Error, CustomStringConvertible {
    let description: String
  }

  @Test func anAgentWhoseViewDocumentCannotBeMadeIsDegradedWithTheReason() async throws {
    let family = try await RealFamily()
    try await family.send(RealFamily.id1)
    let reconciler = Reconciler(
      runner: FoundationProcessRunner(), timeout: .seconds(hangGuard),
      viewDocument: { master, name in
        if name == "bob" { throw NoView(description: "no view for bob") }
        return try master.viewDocument(for: name)
      })

    let report = await reconciler.reconcile(master: family.master, family: "fam")

    let entry = report.degraded.first { $0.agent == "bob" }
    #expect(entry != nil, "the unchecked agent is listed, not skipped: \(report.degraded)")
    #expect(
      entry?.reason.contains("no view for bob") == true,
      "the cause is kept in the reason: \(entry?.reason ?? "none")")
    #expect(report.findings.isEmpty, "nothing is claimed about the unchecked agent")
  }

  @Test func aCorruptOutboxRecordOfTheSenderIsDegradedNotSilent() async throws {
    let family = try await RealFamily()
    try await family.send(RealFamily.id1, file: false)
    family.folder.write("state/alice/outbox/\(RealFamily.id1).json", "{ not json")

    let report = await family.reconcile()

    #expect(
      report.degraded.contains { $0.agent == "alice" && $0.reason.contains(RealFamily.id1) },
      "the unreadable record is named with its mail id: \(report.degraded)")
  }

  @Test func aMissingOutboxRecordStaysSilent() async throws {
    let family = try await RealFamily()
    try await family.send(RealFamily.id1, file: false)

    let report = await family.reconcile()

    #expect(report.findings.isEmpty, "no record, no claim: \(report.findings)")
    #expect(report.degraded.isEmpty, "an absent record is not a failure: \(report.degraded)")
  }

  @Test func aLedgerThatCannotBeReadDegradesTheAgentAndMakesNoClaimAboutHandledMail() async throws {
    let family = try await RealFamily()
    try await family.send(RealFamily.id1)
    _ = try await family.service.run(["acknowledge", try pendingID(family)], as: family.bob)
    let ledger = "\(family.folder.path)/state/bob/ledger.jsonl"
    try JSONLLedger(path: ledger, lockPath: "\(family.folder.path)/state/bob/ledger.lock")
      .markHandled(ItemKey(mailID: RealFamily.id2))
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: ledger)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: ledger)
    }

    let report = await family.reconcile()

    #expect(
      report.degraded.contains { $0.agent == "bob" && $0.reason.contains("ledger") },
      "the unreadable ledger is named: \(report.degraded)")
    #expect(
      report.findings.isEmpty,
      "nothing is claimed about handled mail when the ledger cannot be read: \(report.findings)")
  }
}
