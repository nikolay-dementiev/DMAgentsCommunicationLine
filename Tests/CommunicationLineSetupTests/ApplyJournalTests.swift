import CommunicationLineSetup
import Foundation
import Testing

private func mode(_ url: URL) throws -> Int {
  let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
  return attributes[.posixPermissions] as? Int ?? -1
}

struct ApplyJournalTests {
  private let sha = "ab12"

  @Test func test_aNewJournal_isPrivate() throws {
    let fixture = try SetupFixture()

    let journal = try ApplyJournal.open(planSHA256: sha, home: fixture.home)

    #expect(try mode(journal.url) == 0o600, "for the owner of the account")
    #expect(try mode(journal.url.deletingLastPathComponent()) == 0o700, "and its folder")
    #expect(journal.state == ApplyJournal.State(), "nothing was run")
  }

  @Test func test_whatWasRun_isThereOnTheNextRun() throws {
    let fixture = try SetupFixture()
    do {
      let journal = try ApplyJournal.open(planSHA256: sha, home: fixture.home)
      try journal.start("step-1", writes: [.init(path: "/a", before: nil)])
      try journal.done("step-1", writes: [.init(path: "/a", before: "h1")])
      try journal.start("step-2", writes: [])
      try journal.failed("step-2", code: "declined")
    }

    let state = try ApplyJournal.open(planSHA256: sha, home: fixture.home).state

    #expect(state.started == ["step-1", "step-2"], "begun")
    #expect(state.done == ["step-1"], "ended well")
    #expect(state.after == ["/a": "h1"], "what a done step left")
    #expect(!state.finished, "not the whole plan")
  }

  @Test func test_aFinishedJournal_saysSo() throws {
    let fixture = try SetupFixture()
    do { try ApplyJournal.open(planSHA256: sha, home: fixture.home).finish() }

    #expect(try ApplyJournal.open(planSHA256: sha, home: fixture.home).state.finished, "kept")
  }

  @Test func test_aSecondRunAtTheSameTime_isRefused() throws {
    let fixture = try SetupFixture()
    let first = try ApplyJournal.open(planSHA256: sha, home: fixture.home)

    #expect(throws: ApplyJournal.Failure.busy) {
      try ApplyJournal.open(planSHA256: sha, home: fixture.home)
    }
    withExtendedLifetime(first) {}
  }

  @Test func test_aLineCutByACrash_isDropped_andOtherDamageIsRefused() throws {
    let fixture = try SetupFixture()
    let url: URL
    do {
      let journal = try ApplyJournal.open(planSHA256: sha, home: fixture.home)
      try journal.start("step-1", writes: [])
      url = journal.url
    }
    let text = try String(contentsOf: url, encoding: .utf8)
    try Data((text + #"{"v":1,"event":"do"#).utf8).write(to: url)

    do {
      let journal = try ApplyJournal.open(planSHA256: sha, home: fixture.home)
      #expect(journal.state.started == ["step-1"], "the whole lines count")
      try journal.done("step-1", writes: [])
    }
    #expect(
      try ApplyJournal.open(planSHA256: sha, home: fixture.home).state.done == ["step-1"],
      "a new line does not join the cut one")

    try Data("garbage\n".utf8).write(to: url)
    #expect(throws: ApplyJournal.Failure.damaged) {
      try ApplyJournal.open(planSHA256: sha, home: fixture.home)
    }
  }

  @Test(arguments: ["apply", "link"])
  func test_readingARecord_changesNeitherItsBytesNorItsMode(kind: String) throws {
    let fixture = try SetupFixture()
    let url: URL
    if kind == "apply" {
      let journal = try ApplyJournal.open(planSHA256: sha, home: fixture.home)
      try journal.start("step-1", writes: [])
      url = journal.url
    } else {
      let journal = try LinkJournal.open(planSHA256: sha, home: fixture.home)
      try journal.intend(
        .init(path: "/a", agent: "a", added: Data(), before: "absent", after: "h", temporary: "t"))
      url = journal.url
    }
    let cut = try Data(contentsOf: url) + Data(#"{"v":1,"event":"do"#.utf8)
    try cut.write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)

    if kind == "apply" {
      let state = try ApplyJournal.read(planSHA256: sha, home: fixture.home)
      #expect(state.started == ["step-1"], "the whole lines are read")
    } else {
      let state = try LinkJournal.read(planSHA256: sha, home: fixture.home)
      #expect(state.intents.keys.sorted() == ["/a"], "the whole lines are read")
    }

    #expect(try Data(contentsOf: url) == cut, "\(kind): not a byte is written")
    #expect(try mode(url) == 0o644, "\(kind): and the mode is left")
  }

  @Test func test_aLinkInPlaceOfTheJournal_isNotFollowed() throws {
    let fixture = try SetupFixture()
    let url: URL
    do { url = try ApplyJournal.open(planSHA256: sha, home: fixture.home).url }
    try FileManager.default.removeItem(at: url)
    let other = fixture.root.appendingPathComponent("other")
    try FileManager.default.createSymbolicLink(at: url, withDestinationURL: other)

    #expect(throws: ApplyJournal.Failure.self) {
      try ApplyJournal.open(planSHA256: sha, home: fixture.home)
    }
    #expect(!FileManager.default.fileExists(atPath: other.path), "nothing made behind it")
  }

  @Test func test_whatTheRunAdded_isStillKnownAfterItIsRunAgain() throws {
    let fixture = try SetupFixture()
    let journal = try ApplyJournal.open(planSHA256: "a", home: fixture.home)
    try journal.done("step-1", writes: [], added: true)
    try journal.finish()
    try journal.restart()
    try journal.done("step-1", writes: [], added: false)

    #expect(journal.state.added["step-1"] == true, "the first run added it, so it is the run's")
  }

  @Test func test_whatUndoTookBack_isNoLongerTheRunsWhenItIsRunAgain() throws {
    let fixture = try SetupFixture()
    let journal = try ApplyJournal.open(planSHA256: "b", home: fixture.home)
    try journal.done("step-1", writes: [], added: true)
    try journal.undone("rule:step-1")
    try journal.finish()
    try journal.restart()
    try journal.done("step-1", writes: [], added: false)

    #expect(journal.state.added["step-1"] == false, "found there now, so someone else made it")
  }
}
