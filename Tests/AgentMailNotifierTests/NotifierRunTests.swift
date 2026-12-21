import AgentMailNotifier
import AgentMailNotifierExchange
import Foundation
import Testing

private final class FakeCenter: NotificationCenterPort, @unchecked Sendable {
  private let lock = NSLock()
  var permission = NotificationPermission(
    authorization: .authorized, style: .banner, previews: .always, readAtMs: 0)
  var afterAsk: NotificationPermission.Authorization = .authorized
  /// False stands for a post that macOS takes and never delivers.
  var delivers = true
  var addFails = false
  private(set) var asked = 0
  private(set) var posted: [PostedNotice] = []

  func read() async -> NotificationPermission { lock.withLock { permission } }
  func ask() async throws {
    lock.withLock {
      asked += 1
      permission.authorization = afterAsk
    }
  }
  func post(_ notice: PostedNotice) async throws {
    if addFails { throw CocoaError(.featureUnsupported) }
    lock.withLock { posted.append(notice) }
  }
  func delivered(token: String) async -> Bool {
    lock.withLock { delivers && posted.contains { $0.token == token } }
  }
}

private final class Rig {
  let home = FileManager.default.temporaryDirectory.appendingPathComponent(
    "ntf-" + UUID().uuidString.prefix(8))
  let center = FakeCenter()
  let folder: ExchangeFolder
  let run: NotifierRun

  init() throws {
    folder = ExchangeFolder(path: home.path + "/exchange")
    try folder.create()
    run = NotifierRun(
      folder: folder, center: center, now: { Date(timeIntervalSince1970: 100) }, pause: {})
  }
  deinit {
    do { try FileManager.default.removeItem(at: home) } catch {
      print("could not remove \(home.path): \(error)")
    }
  }

  /// Puts a request in the folder, runs once and returns the answer.
  func answer(
    kind: NotifierRequest.Kind = .post, title: String = "ann has 2 unhandled mails",
    createdAtMs: Int64 = 100_000
  ) async throws -> NotifierOutcome? {
    let id = UUID()
    try folder.write(
      NotifierRequest(
        kind: kind, createdAtMs: createdAtMs, title: title,
        countsTitle: "Mail waits for 1 agent", body: "b", id: "agent.k", thread: "commline",
        agents: []), to: ExchangeFolder.requestName(id))
    let handled = try await run.handleRequest()
    #expect(handled, "the request was taken")
    let name = ExchangeFolder.resultName(id)
    guard FileManager.default.fileExists(atPath: folder.path + "/" + name) else { return nil }
    return try folder.read(NotifierResult.self, from: name).outcome
  }
}

struct NotifierRunTests {
  @Test func test_shown_onlyWhenAllowedOnScreenAndFoundAmongTheDelivered() async throws {
    let cases:
      [(
        NotificationPermission.Authorization, NotificationPermission.Style, Bool,
        NotifierOutcome
      )] = [
        (.authorized, .banner, true, .shown), (.authorized, .alert, true, .shown),
        (.authorized, .none, true, .styleNone), (.provisional, .banner, true, .quietOnly),
        (.denied, .banner, true, .permissionDenied),
        (.notDetermined, .banner, true, .permissionNotAsked),
        (.authorized, .banner, false, .failed),
      ]
    for (authorization, style, delivers, expected) in cases {
      let rig = try Rig()
      rig.center.permission.authorization = authorization
      rig.center.permission.style = style
      rig.center.delivers = delivers

      let outcome = try await rig.answer()

      #expect(outcome == expected, "\(authorization) \(style) delivers \(delivers)")
      #expect(rig.center.asked == 0, "a post never asks")
    }
  }

  @Test func test_aPostThatThrows_isFailed() async throws {
    let rig = try Rig()
    rig.center.addFails = true

    #expect(try await rig.answer() == .failed, "the system refused it")
  }

  @Test func test_withPreviewsHidden_theTitleHasNoName() async throws {
    for previews in [NotificationPermission.Previews.never, .whenUnlocked, .always] {
      let rig = try Rig()
      rig.center.permission.previews = previews

      _ = try await rig.answer()

      let expected = previews == .always ? "ann has 2 unhandled mails" : "Mail waits for 1 agent"
      #expect(rig.center.posted.first?.title == expected, "previews \(previews)")
    }
  }

  @Test func test_textFromTheFile_isCleanedAgain() async throws {
    let rig = try Rig()

    _ = try await rig.answer(title: "a\u{202E}b\u{7}" + String(repeating: "x", count: 200))

    let title = try #require(rig.center.posted.first?.title, "posted")
    #expect(title.hasPrefix("a?b?x"), "no control or direction characters")
    #expect(title.count == 81, "cut at the title limit, with its ellipsis")
  }

  @Test func test_anExpiredRequest_postsNothing() async throws {
    let rig = try Rig()

    let outcome = try await rig.answer(createdAtMs: 100_000 - 60_000)

    #expect(outcome == nil, "nobody waits for it any more")
    #expect(rig.center.posted.isEmpty, "and nothing is posted")
  }

  @Test func test_ask_asksOnce_answersWithThePermission_andKeepsIt() async throws {
    let rig = try Rig()
    rig.center.permission.authorization = .notDetermined

    let outcome = try await rig.answer(kind: .ask)

    #expect(rig.center.asked == 1, "asked")
    #expect(outcome == .shown, "allowed on screen now")
    let kept = try rig.folder.read(NotificationPermission.self, from: ExchangeFolder.settingsName)
    #expect(kept.authorization == .authorized, "status reads this")
    #expect(kept.readAtMs == 100_000, "with the time it was read")
  }

  @Test func test_withNoRequest_nothingHappens() async throws {
    let rig = try Rig()

    #expect(try await rig.run.handleRequest() == false, "a click brings no request")
  }
}
