import AgentMailTestSupport
import Foundation
import Testing

@Suite struct CommlineHarnessTests {
  @Test func aMissingBinaryFolderFailsWithAMessageThatNamesTheFix() {
    do {
      try CommlineTestService.checkBinaries(in: "/nonexistent/test-commline")
      Issue.record("a missing folder must be an error, never a skip")
    } catch {
      let text = "\(error)"
      #expect(text.contains("swift build"), "names the build that makes the programs: \(text)")
      #expect(text.contains("/nonexistent/test-commline"), "names the folder it looked in: \(text)")
    }
  }

  @Test func theProgramsBuiltByThisPackageAreFoundNextToTheTestBundle() throws {
    let directory = try CommlineTestService.builtProgramsDirectory()

    for name in ["commline", "commline-service", "commline-starter"] {
      #expect(
        FileManager.default.isExecutableFile(atPath: "\(directory)/\(name)"),
        "\(name) is built in \(directory)")
    }
  }

  @Test func theServiceStartsServesTwoAgentsSurvivesAStopAndRestart() async throws {
    let service = try await CommlineTestService.start()
    let alice = try await service.addAgent(family: "fam", name: "alice")
    let bob = try await service.addAgent(family: "fam", name: "bob")
    let sent = try await service.run(
      [
        "send", "--to", bob.principalID, "--subject", "hi", "--body", "there", "--mail-id",
        "11111111-1111-4111-8111-111111111111",
      ], as: alice)
    #expect(sent.status == 0, "a send between two test agents works: \(sent.stderr)")
    let inbox = try await service.run(["inbox"], as: bob)
    #expect(inbox.stdout.contains("11111111-1111-4111-8111-111111111111"), "bob sees the Mail-Id")

    await service.stop()
    let down = try await service.run(["inbox"], as: bob)
    #expect(down.status == 3, "a stopped service is unreachable (exit 3), got \(down.status)")

    try await service.restart()
    let after = try await service.run(["inbox"], as: bob)
    #expect(
      after.stdout.contains("11111111-1111-4111-8111-111111111111"), "mail survives a restart")
  }

  @Test func theFolderOfARunIsPrivateAndARestartMarksItsPlaceInTheServiceLog() async throws {
    let service = try await CommlineTestService.start()
    let attributes = try FileManager.default.attributesOfItem(atPath: service.root)
    #expect(
      (attributes[.posixPermissions] as? Int) == 0o700,
      "the folder of a run is owner-only from its creation")

    await service.kill()
    try await service.restart()

    let log = try String(contentsOfFile: "\(service.root)/service.log", encoding: .utf8)
    #expect(
      log.components(separatedBy: "--- service start ---").count == 3,
      "the log says where each of the two runs starts: \(log)")
  }

  @Test func theHarnessNeverUsesTheInstalledStore() async throws {
    let service = try await CommlineTestService.start()
    #expect(service.store.hasPrefix("/tmp/am-"), "the store is a temporary folder")
    #expect(!service.store.contains("Application Support"), "never the installed store")
    #expect(service.commlineBinary.hasPrefix("/tmp/am-"), "a copied binary, not the installed one")
  }

  /// A run that was killed, or that ended before a test object was released, leaves its service
  /// and folder behind; the next run removes them and only them.
  @Test func aServiceLeftByARunThatNoLongerExistsIsStoppedAndItsFolderRemoved() async throws {
    let stale = "/tmp/am-stale-\(UUID().uuidString.prefix(8).lowercased())"
    try FileManager.default.createDirectory(
      atPath: "\(stale)/bin", withIntermediateDirectories: true)
    let script = "\(stale)/bin/commline-service"
    try "#!/bin/sh\nwhile :; do sleep 1; done >/dev/null 2>&1\n".write(
      toFile: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
    let service = Process()
    service.executableURL = URL(fileURLWithPath: script)
    try service.run()
    let owner = Process()
    owner.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try owner.run()
    #expect(await exited(owner), "the owner process is gone: its id is certainly stale")
    // The owner file goes last: a sweep of a parallel test acts on a folder only once it names a
    // dead owner, and by then the service file must be there.
    try "\(service.processIdentifier)\n".write(
      toFile: "\(stale)/service.pid", atomically: true, encoding: .utf8)
    try "\(owner.processIdentifier)\n".write(
      toFile: "\(stale)/owner.pid", atomically: true, encoding: .utf8)

    CommlineTestService.sweepStaleServices()

    #expect(await exited(service), "the orphaned service ended")
    #expect(!service.isRunning, "the orphaned service was stopped")
    #expect(!FileManager.default.fileExists(atPath: stale), "and its folder removed")
    if service.isRunning { service.terminate() }
    try? FileManager.default.removeItem(atPath: stale)
  }

  @Test func aServiceOfARunThatIsStillAliveIsLeftAlone() async throws {
    let live = try await CommlineTestService.start()
    CommlineTestService.sweepStaleServices()
    #expect(
      FileManager.default.fileExists(atPath: live.root), "a running test's folder is not removed")
    #expect(try await live.run(["principal", "list"]).status == 0, "and its service still answers")
  }

  @Test func aLinkNamedLikeATestFolderIsNeitherFollowedNorRemoved() async throws {
    let target = "/tmp/sweep-target-\(UUID().uuidString.prefix(8).lowercased())"
    try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: true)
    let owner = Process()
    owner.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try owner.run()
    #expect(await exited(owner), "the owner process is gone")
    try "\(owner.processIdentifier)\n".write(
      toFile: "\(target)/owner.pid", atomically: true, encoding: .utf8)
    let link = "/tmp/am-link-\(UUID().uuidString.prefix(8).lowercased())"
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)
    defer {
      try? FileManager.default.removeItem(atPath: link)
      try? FileManager.default.removeItem(atPath: target)
    }

    CommlineTestService.sweepStaleServices()

    #expect(FileManager.default.fileExists(atPath: link), "the link was left alone")
    #expect(
      FileManager.default.fileExists(atPath: "\(target)/owner.pid"),
      "and nothing behind it was touched")
  }
}

/// True once `process` has ended, without blocking a thread of the pool.
private func exited(_ process: Process, within limit: Duration = .seconds(hangGuard)) async -> Bool
{
  await eventually(within: limit) { !process.isRunning }
}
