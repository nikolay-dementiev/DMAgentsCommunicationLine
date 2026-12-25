import AgentMailNotifierExchange
import Darwin
import Foundation
import Testing

private final class Home {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    "ntf-" + UUID().uuidString.prefix(8))
  var paths: NotifierPaths { NotifierPaths(home: url.path) }
  var folder: ExchangeFolder { ExchangeFolder(path: paths.exchange) }
  deinit {
    do { try FileManager.default.removeItem(at: url) } catch {
      print("could not remove \(url.path): \(error)")
    }
  }
}

private let request = NotifierRequest(
  createdAtMs: 1_000, title: "ann has 1 unhandled mail",
  countsTitle: "Mail waits for 1 agent", body: "b", id: "agent.k", thread: "commline",
  agents: [WaitingAgent(name: "ann", family: "shop", count: 1, sinceMs: 500)])

private func mode(_ path: String) -> mode_t {
  var info = stat()
  return lstat(path, &info) == 0 ? info.st_mode & 0o777 : 0
}

struct ExchangeFolderTests {
  @Test func test_aWrittenDocument_comesBackAsItWas_andOnlyTheOwnerCanReadIt() throws {
    let home = Home()
    try home.folder.create()

    try home.folder.write(request, to: "a.request.json")

    let read = try home.folder.read(NotifierRequest.self, from: "a.request.json")
    #expect(read == request, "the same request")
    #expect(mode(home.paths.exchange) == 0o700, "the folder is private")
    #expect(mode(home.paths.exchange + "/a.request.json") == 0o600, "the file is private")
  }

  @Test func test_aFileOthersCanRead_orALink_isRefused() throws {
    let home = Home()
    try home.folder.create()
    try home.folder.write(request, to: "a.request.json")
    #expect(chmod(home.paths.exchange + "/a.request.json", 0o644) == 0, "opened to others")
    try home.folder.write(request, to: "real.json")
    #expect(
      symlink(home.paths.exchange + "/real.json", home.paths.exchange + "/b.request.json") == 0,
      "a link was planted")

    for name in ["a.request.json", "b.request.json"] {
      #expect(throws: ExchangeError.self, "\(name) is not trusted") {
        _ = try home.folder.read(NotifierRequest.self, from: name)
      }
    }
  }

  @Test func test_aFolderThatIsALink_orOpenToOthers_isRefused() throws {
    let home = Home()
    try home.folder.create()
    let elsewhere = ExchangeFolder(path: home.url.path + "/elsewhere")
    try elsewhere.create()
    let linked = home.url.path + "/linked"
    #expect(symlink(elsewhere.path, linked) == 0, "a link to a good folder")

    #expect(throws: ExchangeError.self, "a link is not a folder of its own") {
      try ExchangeFolder(path: linked).write(request, to: "a.request.json")
    }
    #expect(chmod(home.paths.exchange, 0o755) == 0, "opened to others")
    #expect(throws: ExchangeError.self, "an existing folder is checked, not trusted") {
      try home.folder.write(request, to: "a.request.json")
    }
  }

  @Test func test_aFolderAroundItThatIsOpenToOthers_isRefused() throws {
    let home = Home()
    try home.folder.create()
    #expect(chmod(home.paths.folder, 0o755) == 0, "opened to others")

    #expect(throws: ExchangeError.self, "the folder around it is checked too") {
      try home.folder.write(request, to: "a.request.json")
    }
  }

  @Test func test_aNameThatLeavesTheFolder_orAFileTooLarge_isRefused() throws {
    let home = Home()
    try home.folder.create()

    #expect(throws: ExchangeError.self, "a name is a name, not a path") {
      try home.folder.write(request, to: "../x.json")
    }
    var large = request
    large.body = String(repeating: "x", count: ExchangeFolder.sizeCap)
    try home.folder.write(large, to: "big.json")
    #expect(throws: ExchangeError.self, "over the cap") {
      _ = try home.folder.read(NotifierRequest.self, from: "big.json")
    }
  }

  @Test func test_aRequestIsClaimedOnce() throws {
    let home = Home()
    try home.folder.create()
    let id = UUID()
    try home.folder.write(request, to: ExchangeFolder.requestName(id))

    let first = try home.folder.claimRequest()
    let second = try home.folder.claimRequest()

    #expect(first?.id == id, "the id comes from the file name")
    #expect(first?.request == request, "with its request")
    #expect(second == nil, "nothing is left to claim")
  }

  @Test func test_theSweep_removesOldRequestsAndResults_andKeepsTheSettingsAndTheWindow() throws {
    let home = Home()
    try home.folder.create()
    let id = UUID()
    let names = [
      ExchangeFolder.requestName(id), ExchangeFolder.resultName(id), ExchangeFolder.settingsName,
      ExchangeFolder.windowName,
    ]
    for name in names { try home.folder.write(request, to: name) }

    try home.folder.sweep(now: Date().addingTimeInterval(601))

    let left = try FileManager.default.contentsOfDirectory(atPath: home.paths.exchange).sorted()
    #expect(
      left == [ExchangeFolder.settingsName, ExchangeFolder.windowName].sorted(),
      "only what is named a request or a result goes")
  }
}

extension ExchangeFolderTests {
  /// The folder is private to the account, not to the program: any other program of the same
  /// person can put a file there.
  @Test func test_theSweep_removesOnlyWhatTheExchangeCanHaveWritten() throws {
    let home = Home()
    try home.folder.create()
    let id = UUID().uuidString
    let written = [
      "\(id).request.json", "\(id).result.json", "\(id).request.json.claimed", ".\(id).new",
    ]
    let foreign = [
      "draft.new", ".draft.new", "\(id).new", "notes.request.json", "notes.result.json",
      "notes.claimed",
    ]
    for name in written + foreign {
      try Data().write(to: URL(fileURLWithPath: home.paths.exchange + "/" + name))
    }

    try home.folder.sweep(now: Date().addingTimeInterval(601))

    let left = try FileManager.default.contentsOfDirectory(atPath: home.paths.exchange).sorted()
    #expect(left == foreign.sorted(), "another program's files stay: \(left)")
  }
}
