import CommunicationLineDomain
import Foundation

/// Why a page of events was refused.
public enum EventsError: Error, Equatable {
  /// The caller asked to continue after a position higher than any the store ever gave: the store
  /// was replaced or restored from a copy.
  case positionUnknown(requested: Int64, head: Int64)
  /// The caller or the service already follows with the most runs `limits.followers.principal` and
  /// `limits.followers.global` allow.
  case tooManyFollowers
  /// The run name is empty, longer than 64 characters or holds a character outside letters, digits,
  /// hyphen and underscore.
  case invalidRun
  /// One event alone is larger than a frame of `limit` bytes (`service.frame_max`), so no run can
  /// pass `position`.
  case frameTooLarge(position: Int64, limit: Int)
}

/// An event the caller may read, with everything its line needs.
public struct ReadableEvent: Equatable, Sendable {
  public enum Content: Equatable, Sendable {
    case message(StoredMessage)
    case acknowledged(recipient: PrincipalID, at: Date, message: EventMessageSummary)
  }

  public let position: Int64
  public let content: Content

  public init(position: Int64, content: Content) {
    self.position = position
    self.content = content
  }

  /// The principals whose names the line of this event shows.
  public var involved: [PrincipalID] {
    switch content {
    case .message(let message): return [message.sender] + message.recipients
    case .acknowledged(let recipient, _, let message): return [message.sender, recipient]
    }
  }
}

/// One page of the events the caller may read.
public struct EventPage: Equatable, Sendable {
  public let events: [ReadableEvent]
  /// How every principal of the events is named now.
  public let names: [PrincipalID: PrincipalName]
  /// Every position up to this one was looked at: what the caller may read is in `events`, the
  /// rest is not for it. The caller continues after it.
  public let through: Int64
  /// The highest position the store ever gave.
  public let head: Int64

  public init(
    events: [ReadableEvent], names: [PrincipalID: PrincipalName], through: Int64, head: Int64
  ) {
    self.events = events
    self.names = names
    self.through = through
    self.head = head
  }

  /// The first `count` events and the names they need. The page ends before the next event, so
  /// the caller's next page starts with it.
  public func prefix(_ count: Int) -> EventPage {
    guard count < events.count else { return self }
    let kept = Array(events.prefix(count))
    let ids = Set(kept.flatMap(\.involved))
    return EventPage(
      events: kept, names: names.filter { ids.contains($0.key) },
      through: events[count].position - 1, head: head)
  }
}

/// The events a caller may read, a page at a time. A page is read, checked against the rights of the
/// moment and sized to fit one frame.
public struct EventService {
  /// How many events one page looks at, readable or not.
  public static let examinedPerPage = 1_000
  /// What a frame keeps free for the fields around the events.
  static let frameReserve = 65_536
  /// One byte of a body or subject becomes at most six in JSON (`\u0000`).
  private static let escapedBytes = 6

  private let store: any EventStore
  private let rights: any RightsStore
  private let authenticator: any Authenticating
  private let clock: any WallClock
  private let room: Int

  /// `frameBytes` is the largest frame the service writes (`service.frame_max`).
  public init(
    store: any EventStore, rights: any RightsStore, authenticator: any Authenticating,
    clock: any WallClock, frameBytes: Int
  ) {
    self.store = store
    self.rights = rights
    self.authenticator = authenticator
    self.clock = clock
    room = frameBytes - Self.frameReserve
  }

  /// The events above `position` the caller may read. Rights are those of the moment of the read:
  /// one set of grants and one clock reading decide the whole page.
  ///
  /// - Throws: ``EventsError/positionUnknown(requested:head:)`` when `position` is above the head.
  public func page(token: CredentialToken, after position: Int64) throws -> EventPage {
    guard case .principal(let reader) = try authenticator.authenticate(token) else {
      throw IdentityError.principalCredentialRequired
    }
    let scan = try store.scan(after: position, limit: Self.examinedPerPage)
    guard position <= scan.head else {
      throw EventsError.positionUnknown(requested: position, head: scan.head)
    }
    let grants = try rights.readGrants().map(\.grant)
    let now = clock.now()

    var chosen: [StoredEvent] = []
    var used = 0
    var through = scan.through
    for event in scan.events {
      let message = event.message
      // A message whose deliveries retention has already removed is on its way out of the store.
      guard !message.recipients.isEmpty else { continue }
      let meta = MessageMeta(
        sender: message.sender, recipients: Set(message.recipients), family: message.family)
      guard AccessPolicy.canRead(principal: reader, meta: meta, grants: grants, now: now) else {
        continue
      }
      let cost = Self.cost(of: event)
      if !chosen.isEmpty, used + cost > room {
        // Everything below this event was looked at; the next page starts with it.
        through = event.position - 1
        break
      }
      used += cost
      chosen.append(event)
    }

    let readable = try readableEvents(chosen)
    return EventPage(
      events: readable, names: try names(of: readable), through: through, head: scan.head)
  }

  // MARK: - Helpers

  /// What an event may take of a frame, at its worst: the escaped text and the fixed fields.
  private static func cost(of event: StoredEvent) -> Int {
    let message = event.message
    let text: Int
    switch event.kind {
    case .message: text = message.bodyBytes + message.subject.utf8.count
    case .acknowledged: text = 0
    }
    return text * escapedBytes + message.recipients.count * 128 + 2_048
  }

  private func readableEvents(_ events: [StoredEvent]) throws -> [ReadableEvent] {
    let bodies = try store.bodies(
      ofMessages: events.compactMap { event in
        if case .message = event.kind { return event.message.sequence }
        return nil
      })
    return events.compactMap { event -> ReadableEvent? in
      let summary = event.message
      switch event.kind {
      case .message:
        // A body that is gone means the message was deleted after the page was read: no event.
        guard let body = bodies[summary.sequence] else { return nil }
        let stored = StoredMessage(
          id: summary.id, mailID: summary.mailID, sender: summary.sender, family: summary.family,
          recipients: summary.recipients, subject: summary.subject, body: body,
          createdAt: summary.createdAt)
        return ReadableEvent(position: event.position, content: .message(stored))
      case .acknowledged(let recipient, let time):
        return ReadableEvent(
          position: event.position,
          content: .acknowledged(recipient: recipient, at: time, message: summary))
      }
    }
  }

  private func names(of events: [ReadableEvent]) throws -> [PrincipalID: PrincipalName] {
    try store.names(of: Set(events.flatMap(\.involved)))
  }
}
