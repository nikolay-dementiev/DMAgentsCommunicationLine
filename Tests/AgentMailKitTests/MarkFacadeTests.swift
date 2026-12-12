import AgentMailKit
import Foundation
import Testing

@Suite struct MarkFacadeTests {
  private func facade(_ world: ToolWorld, _ agent: String = "alice") throws -> MasterFile.Facade? {
    try MasterFile.parse(world.masterBytes).agents[agent]?.facade
  }

  private func json(_ result: KitResult) throws -> [String: Any] {
    try #require(
      try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any],
      "stdout is JSON: \(result.stdout) \(result.stderr)")
  }

  @Test func bothStepsNeedATerminal() async throws {
    let world = try ToolWorld()
    let before = world.masterBytes
    for arguments in [
      ["mark-facade", "alice", "--begin"], ["mark-facade", "alice"],
    ] {
      let result = await world.run(
        .settings, arguments, terminal: ScriptedTerminal(interactive: false))
      #expect(result.status == 3, "\(arguments) is refused without a terminal")
    }
    #expect(world.masterBytes == before, "nothing changed")
  }

  @Test func beginningRecordsTheReferenceTimeAndDropsAnOldVerification() async throws {
    let world = try ToolWorld()
    let clock = ManualClock(5000)
    let result = await world.run(
      .settings, ["mark-facade", "bob", "--begin", "--json"], terminal: ScriptedTerminal(),
      clock: clock)
    #expect(result.status == 0, "done: \(result.stderr)")
    #expect(
      try facade(world, "bob") == MasterFile.Facade(referenceMs: 5000, verifiedMs: nil),
      "the reference is the time of the begin; an earlier verification no longer counts")
    #expect(world.logLines().last?["to"] as? String == "marking", "logged")
  }

  @Test func completingWithoutABeginIsRefused() async throws {
    let world = try ToolWorld()
    let result = await world.run(
      .settings, ["mark-facade", "alice", "--json"], terminal: ScriptedTerminal(answers: ["y"]))
    #expect(result.status == 3, "refused")
    #expect(
      (try json(result)["refusal"] as? [String: Any])?["code"] as? String == "marking_not_started",
      "named by its code")
  }

  private func begin(_ world: ToolWorld, at time: Int64) async {
    _ = await world.run(
      .settings, ["mark-facade", "alice", "--begin"], terminal: ScriptedTerminal(),
      clock: ManualClock(time))
  }

  @Test func anEventFromBeforeTheBeginDoesNotCount() async throws {
    let world = try ToolWorld()
    world.plantEvent(
      agent: "alice", atMs: 9999, kind: "status_run", detail: "mode=file source=script")
    world.plantEvent(
      agent: "alice", atMs: 10_000, kind: "status_run", detail: "mode=file source=script")
    await begin(world, at: 10_000)
    let result = await world.run(
      .settings, ["mark-facade", "alice", "--json"], terminal: ScriptedTerminal(answers: ["y"]),
      clock: ManualClock(20_000))
    #expect(result.status == 3, "an event at or before the reference is no proof")
    #expect(
      (try json(result)["refusal"] as? [String: Any])?["code"] as? String == "no_facade_proof",
      "named by its code")
    #expect(try facade(world)?.verifiedMs == nil, "not verified")
  }

  @Test(arguments: [
    ("other_event", "mode=file source=script"), ("status_run", "mode=file source=cache"),
    ("status_run", "mode=file source=none"),
  ])
  func onlyARunAgainstTheViewScriptCounts(kind: String, detail: String) async throws {
    let world = try ToolWorld()
    await begin(world, at: 10_000)
    world.plantEvent(agent: "alice", atMs: 15_000, kind: kind, detail: detail)
    let result = await world.run(
      .settings, ["mark-facade", "alice"], terminal: ScriptedTerminal(answers: ["y"]),
      clock: ManualClock(20_000))
    #expect(result.status == 3, "\(kind) \(detail) is no proof")
  }

  @Test func aFacadeRunAfterTheBeginVerifiesTheMarkerAndUnlocksTheFlip() async throws {
    let world = try ToolWorld()
    await begin(world, at: 10_000)
    world.plantEvent(
      agent: "alice", atMs: 15_000, kind: "status_run", detail: "mode=file source=script")
    let result = await world.run(
      .settings, ["mark-facade", "alice", "--json"], terminal: ScriptedTerminal(answers: ["y"]),
      clock: ManualClock(20_000))
    #expect(result.status == 0, "done: \(result.stderr)")
    #expect(
      try facade(world) == MasterFile.Facade(referenceMs: 10_000, verifiedMs: 20_000),
      "verified at the time of the completion")
    let flip = await world.run(
      .flip, ["alice", "dual"], terminal: ScriptedTerminal(answers: ["y"]))
    #expect(flip.status == 0, "the marker is what mail-flip needed: \(flip.stderr)")
  }

  @Test func damagedLinesAreSkippedAndALinkedLogIsRefused() async throws {
    let world = try ToolWorld()
    await begin(world, at: 10_000)
    world.plantEvent(
      agent: "alice", atMs: 15_000, kind: "status_run", detail: "mode=file source=script")
    let path = "\(world.root)/state/alice/events.jsonl"
    let good = try String(contentsOfFile: path, encoding: .utf8)
    try ("not json\n{\"torn\":\n" + good).write(toFile: path, atomically: true, encoding: .utf8)
    let ok = await world.run(
      .settings, ["mark-facade", "alice"], terminal: ScriptedTerminal(answers: ["y"]),
      clock: ManualClock(20_000))
    #expect(ok.status == 0, "damaged lines do not hide a good one: \(ok.stderr)")
    await begin(world, at: 30_000)
    try FileManager.default.removeItem(atPath: path)
    try FileManager.default.createSymbolicLink(
      atPath: path, withDestinationPath: world.folder.write("decoy", good))
    let linked = await world.run(
      .settings, ["mark-facade", "alice"], terminal: ScriptedTerminal(answers: ["y"]),
      clock: ManualClock(40_000))
    #expect(linked.status == 3, "an event log behind a link is no proof")
  }

  @Test func decliningLeavesTheMasterAlone() async throws {
    let world = try ToolWorld()
    await begin(world, at: 10_000)
    world.plantEvent(
      agent: "alice", atMs: 15_000, kind: "status_run", detail: "mode=file source=script")
    let before = world.masterBytes
    let result = await world.run(
      .settings, ["mark-facade", "alice"], terminal: ScriptedTerminal(answers: ["n"]),
      clock: ManualClock(20_000))
    #expect(result.status == 3, "declined is a refusal")
    #expect(world.masterBytes == before, "nothing changed")
  }

  @Test func aRefusalWhoseLogLineCannotBeWrittenSaysSo() async throws {
    let world = try ToolWorld()
    try FileManager.default.createDirectory(
      atPath: "\(world.settingsDir)/flips.log", withIntermediateDirectories: true)
    let result = await world.run(
      .settings, ["mark-facade", "alice", "--begin"], terminal: ScriptedTerminal(interactive: false)
    )
    #expect(result.status == 3, "refused without a terminal: \(result.stderr)")
    #expect(result.stderr.contains("flips.log"), "the missing log line is reported")
  }
}
