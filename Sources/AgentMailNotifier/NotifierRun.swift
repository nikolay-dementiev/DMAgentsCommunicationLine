import AgentMailNotifierExchange
import AgentMailWakeState
import Foundation

/// One notification as it is given to the system.
public struct PostedNotice: Equatable, Sendable {
  public var id: String
  public var thread: String
  public var title: String
  public var body: String
  /// Tells this post from an earlier one with the same id.
  public var token: String

  public init(id: String, thread: String, title: String, body: String, token: String) {
    self.id = id
    self.thread = thread
    self.title = title
    self.body = body
    self.token = token
  }
}

/// The notification centre of the system, as far as this program needs it.
public protocol NotificationCenterPort: Sendable {
  func read() async -> NotificationPermission
  func ask() async throws
  func post(_ notice: PostedNotice) async throws
  /// Whether the post that carried `token` is among the delivered notifications.
  func delivered(token: String) async -> Bool
}

/// One start of the program: take a request, do it, write the answer and what the system allows.
public struct NotifierRun: Sendable {
  /// A request older than its sender waits for is not acted on.
  private static let postLife: TimeInterval = 10
  private static let askLife: TimeInterval = 150
  /// How often the delivered list is looked at after a post.
  private static let looks = 10

  private let folder: ExchangeFolder
  private let center: any NotificationCenterPort
  private let now: @Sendable () -> Date
  private let pause: @Sendable () async -> Void

  public init(
    folder: ExchangeFolder, center: any NotificationCenterPort,
    now: @escaping @Sendable () -> Date = { Date() },
    pause: @escaping @Sendable () async -> Void = {
      // A cancelled wait only makes the next look come sooner.
      do { try await Task.sleep(for: .milliseconds(100)) } catch {}
    }
  ) {
    self.folder = folder
    self.center = center
    self.now = now
    self.pause = pause
  }

  /// False when there was no request: the program was started by a click or by hand.
  public func handleRequest() async throws -> Bool {
    guard let claimed = try folder.claimRequest() else { return false }
    let request = claimed.request
    let life = request.kind == .ask ? Self.askLife : Self.postLife
    guard now().timeIntervalSince1970 - Double(request.createdAtMs) / 1000 <= life else {
      return true
    }
    let outcome: NotifierOutcome
    switch request.kind {
    case .ask:
      var failed = false
      do { try await center.ask() } catch { failed = true }
      let refusal = Self.refusal(of: await center.read())
      outcome = refusal ?? (failed ? .failed : .shown)
    case .post:
      outcome = await post(request, token: claimed.id.uuidString)
    }
    try await keepPermission()
    try folder.write(NotifierResult(outcome: outcome), to: ExchangeFolder.resultName(claimed.id))
    return true
  }

  public func keepPermission() async throws {
    var permission = await center.read()
    permission.readAtMs = Int64(now().timeIntervalSince1970 * 1000)
    try folder.write(permission, to: ExchangeFolder.settingsName)
  }

  private func post(_ request: NotifierRequest, token: String) async -> NotifierOutcome {
    let permission = await center.read()
    if let refusal = Self.refusal(of: permission), refusal != .styleNone { return refusal }
    let title = permission.previews == .always ? request.title : request.countsTitle
    do {
      try await center.post(
        PostedNotice(
          id: Display.safe(request.id, limit: Display.bodyLimit), thread: request.thread,
          title: Display.safe(title, limit: Display.titleLimit),
          body: Display.safe(request.body, limit: Display.bodyLimit), token: token))
    } catch {
      return .failed
    }
    // The system takes a post without an error even when nothing is shown, so it is looked for.
    if let refusal = Self.refusal(of: permission) { return refusal }
    for _ in 0..<Self.looks {
      if await center.delivered(token: token) { return .shown }
      await pause()
    }
    return .failed
  }

  private static func refusal(of permission: NotificationPermission) -> NotifierOutcome? {
    switch permission.authorization {
    case .notDetermined: return .permissionNotAsked
    case .denied: return .permissionDenied
    case .provisional: return .quietOnly
    case .authorized: return permission.style == .none ? .styleNone : nil
    }
  }
}
