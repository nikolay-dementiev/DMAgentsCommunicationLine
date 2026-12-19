import Foundation
import Testing

/// `resend` while the settings script fails and the cached settings may name a mailbox that is no
/// longer the agent's: only a write to that mailbox needs fresh settings.
@Suite(.serialized) struct ResendStaleSettingsTests {
  private static let retired =
    #"{"version":1,"families":{"fam":{"retired":true}},"agents":{"alice":{"family":"fam"}}}"#
  private static let send = [
    "--as", "alice", "--channel-timeout", "2", "--json", "send", "--to", "bob", "--tag", "T",
    "--subject", "s", "--body-file", "-",
  ]

  private func makeStale(_ world: World) throws {
    let settings = "\(world.home)/.config/agent-mail"
    try Self.retired.write(
      toFile: "\(settings)/agents_settings.json", atomically: true, encoding: .utf8)
    try "#!/bin/bash\nexit 1\n".write(
      toFile: "\(settings)/agents_settings_alice.sh", atomically: true, encoding: .utf8)
  }

  private func sent(_ world: World, status: Int32) async throws -> String {
    let run = try await world.run(Self.send, stdin: "body\n")
    try #require(run.status == status, "send: \(run.stdout) \(run.stderr)")
    return try #require(try run.json()["mail_id"] as? String, "Mail-Id")
  }

  private func resend(_ world: World, _ mailID: String) async throws -> Outcome {
    try await world.run(["--as", "alice", "resend", mailID])
  }

  private func moveMailbox(_ world: World, away: Bool) throws {
    let box = world.folder.file("box/MAILBOX.md")
    let (from, to) = away ? (box, box + ".away") : (box + ".away", box)
    try FileManager.default.moveItem(atPath: from, toPath: to)
  }

  @Test func aMessageThatWentToCommlineOnlyCanBeResent() async throws {
    let world = try await World(bobMode: "commline")
    let mailID = try await sent(world, status: 0)
    try makeStale(world)

    let run = try await resend(world, mailID)

    #expect(run.status == 0, "nothing needs the mailbox: \(run.stdout) \(run.stderr)")
    #expect(world.folder.read("box/MAILBOX.md") == "", "and nothing is written to it")
  }

  @Test func theMissingCommlineCopyIsSentWhenTheFileCopyIsAlreadyThere() async throws {
    let world = try await World()
    await world.service.stop()
    let mailID = try await sent(world, status: 3)
    try await world.service.restart()
    try makeStale(world)
    let before = world.folder.read("box/MAILBOX.md")

    let run = try await resend(world, mailID)

    #expect(run.status == 0, "the commline copy is sent: \(run.stdout) \(run.stderr)")
    #expect(world.folder.read("box/MAILBOX.md") == before, "the mailbox is not written")
  }

  @Test func aMissingFileCopyIsNotWrittenAndTheRunSaysWhy() async throws {
    let world = try await World()
    try moveMailbox(world, away: true)
    let mailID = try await sent(world, status: 3)
    try moveMailbox(world, away: false)
    try makeStale(world)

    let run = try await resend(world, mailID)
    let said = run.stdout + run.stderr

    #expect(run.status == 3, "one copy stays missing: \(said)")
    #expect(said.contains("file skipped"), "the channel is named: \(said)")
    #expect(said.contains("settings"), "and the cause: \(said)")
    #expect(world.folder.read("box/MAILBOX.md") == "", "nothing is written to the mailbox")
  }

  @Test func aMessageThatOnlyTheMailboxCanStillTakeIsRefused() async throws {
    let world = try await World(bobMode: "file")
    await world.service.stop()
    try moveMailbox(world, away: true)
    let mailID = try await sent(world, status: 1)
    try moveMailbox(world, away: false)
    try await world.service.restart()
    try makeStale(world)

    let run = try await resend(world, mailID)

    #expect(run.status == 1, "refused: \(run.stdout) \(run.stderr)")
    #expect(run.stderr.contains("nothing was sent"), "and says so: \(run.stderr)")
    #expect(world.folder.read("box/MAILBOX.md") == "", "nothing is written to the mailbox")
  }
}
