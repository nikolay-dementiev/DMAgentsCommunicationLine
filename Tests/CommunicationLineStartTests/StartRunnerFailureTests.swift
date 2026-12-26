import CommunicationLineDomain
import CommunicationLineStart
import Darwin
import Foundation
import Testing

/// The runner when something it needs fails.
final class StartRunnerFailureTests {
  private let world = RunnerWorld()
  private let store: URL

  init() throws {
    store = FileManager.default.temporaryDirectory.appendingPathComponent(
      "runner-failure-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: false)
  }

  deinit { try? FileManager.default.removeItem(at: store) }

  private func folder() throws -> StartFolder {
    let opened = try StartFolder.open(storeFolder: store, complain: { _ in })
    return try #require(opened, "nobody else holds it")
  }

  /// The runner of the world, with the real files.
  private func runner(on folder: StartFolder) -> StartRunner {
    StartRunner(
      service: world, starter: world,
      files: StartRunnerFiles(
        journal: folder, state: folder, log: folder, isStopped: { [world] in world.stopped }),
      now: { [world] in world.now })
  }

  @Test func test_aReportThatFailsForTheMoment_isRepeated_andTheStartIsNotCalledUnposted() {
    world.waits(world.alpha)
    world.reportError = .refused("internal")
    let runner = world.runner()
    _ = runner.look()
    world.open(1, world.alpha)
    world.waiting = []
    world.events = []

    _ = runner.look()
    #expect(world.journalled == 1, "the note stays until the service takes the word")
    world.reportError = nil
    _ = runner.look()

    #expect(world.events == ["report 1 posted", "clear"], "the same word, once it is taken")
  }

  @Test func test_aFirstLookWithoutTheService_saysNothingAboutAnybody() throws {
    world.waits(world.alpha)
    world.serviceError = .unreachable

    _ = runner(on: try folder()).look()

    let read = try StartStateReading.read(storeFolder: store, now: world.now)
    #expect(read?.status(of: world.alpha) == AgentStatus(.unknown), "not off")
  }

  @Test func test_aNoteThatCannotBeRead_countsAsPosted() throws {
    let files = try folder()
    try Data("not-a-number".utf8).write(to: store.appendingPathComponent("start/journal"))
    world.open(3, world.alpha)

    _ = runner(on: files).look()

    #expect(world.events == ["report 3 posted"], "the line may be there")
  }

  @Test func test_aStopWhileTheServiceIsAway_isStillPassedToOpenStarts() {
    world.open(4, world.beta, posted: true)
    let runner = world.runner()
    _ = runner.look()

    world.serviceError = .unreachable
    world.stopped = true
    _ = runner.look()

    #expect(world.events == ["stop 4"], "the stop needs no service")
  }

  @Test func test_aRefusalForTheStop_isForgottenWhenTheStopIsGone() {
    world.waits(world.alpha)
    world.answers[world.alpha] = .refused(reason: "stopped", retryAt: nil)
    let runner = world.runner()
    _ = runner.look()

    world.answers = [:]
    world.now += 15
    world.events = []
    _ = runner.look()

    #expect(world.events.first == "reserve alpha", "asked at the next look")
  }

  @Test func test_aRefusalBecauseNothingWaited_doesNotHideMailThatCountsAgain() {
    world.waits(world.alpha)
    world.answers[world.alpha] = .refused(reason: "nothing_waits", retryAt: nil)
    let runner = world.runner()
    _ = runner.look()

    world.answers = [:]
    world.now += 15
    world.events = []
    _ = runner.look()

    #expect(world.events.first == "reserve alpha", "asked, for the service says it waits")
  }

  @Test func test_aLogThatIsAnotherFileUnderASecondName_isLeftAlone() throws {
    var complaints: [String] = []
    let opened = try StartFolder.open(storeFolder: store, complain: { complaints.append($0) })
    let files = try #require(opened, "nobody else holds it")
    let other = store.appendingPathComponent("other")
    let content = Data(repeating: 0x61, count: (1 << 20) + 1)
    try content.write(to: other)
    try FileManager.default.linkItem(at: other, to: store.appendingPathComponent("start/start.log"))

    files.note("posted", agent: nil, start: nil)

    #expect(try Data(contentsOf: other) == content, "not shortened and not written")
    #expect(complaints.count == 1, "and said")
  }

  @Test func test_aStateDatedAheadOfTheClock_saysNothingAboutNow() throws {
    let files = try folder()
    try files.write([world.alpha: AgentStatus(.ready)], stopped: false, at: world.now)

    let read = try StartStateReading.read(storeFolder: store, now: world.now - 3600)

    #expect(read?.agents == nil, "the clock was set back")
  }

  /// A child of the process holds a copy of the descriptor between its fork and its exec.
  @Test func test_theLockIsFree_whenTheRunnerIsGone_whateverStillHoldsItsDescriptor() throws {
    var files: StartFolder? = try folder()
    let path = store.appendingPathComponent("start/lock").resolvingSymlinksInPath().path
    let held = (0..<1024).first { descriptor in
      var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
      guard fcntl(Int32(descriptor), F_GETPATH, &buffer) == 0 else { return false }
      let name = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init), as: UTF8.self)
      return URL(fileURLWithPath: name).resolvingSymlinksInPath().path == path
    }
    let copy = dup(Int32(try #require(held, "the runner holds its lock file")))
    defer { close(copy) }
    #expect(files != nil, "held until here")

    files = nil

    let next = try StartFolder.open(storeFolder: store, complain: { _ in })
    #expect(next != nil, "the next runner gets the store")
  }
}
