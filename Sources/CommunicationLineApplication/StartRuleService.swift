import CommunicationLineDomain
import Foundation

/// Why a change of the rights to start was refused. Nothing is stored when one of these is thrown.
public enum StartRuleError: Error, Equatable {
  case unsupportedKind(String)
  case ownSource
  case unknownRule(Int64)
}

/// An agent with pending letters that a live rule counts, and nothing about the letters themselves.
public struct WaitingAgent: Sendable, Equatable {
  public let principal: PrincipalID
  public let kinds: [StartKind]
  public let count: Int
  public let oldestAt: Date

  public init(principal: PrincipalID, kinds: [StartKind], count: Int, oldestAt: Date) {
    self.principal = principal
    self.kinds = kinds
    self.count = count
    self.oldestAt = oldestAt
  }

  /// Where a page that ends with this agent goes on. It says nothing that the entry does not.
  public var cursor: StartCursor {
    StartCursor(
      oldestAtMilliseconds: Int64((oldestAt.timeIntervalSince1970 * 1000).rounded()),
      agent: principal)
  }
}

public struct StartCursor: Sendable, Equatable {
  public let oldestAtMilliseconds: Int64
  public let agent: PrincipalID

  public init(oldestAtMilliseconds: Int64, agent: PrincipalID) {
    self.oldestAtMilliseconds = oldestAtMilliseconds
    self.agent = agent
  }
}

public struct WaitingPage: Sendable, Equatable {
  public let agents: [WaitingAgent]
  public let next: StartCursor?

  public init(agents: [WaitingAgent], next: StartCursor?) {
    self.agents = agents
    self.next = next
  }

  /// The first `count` agents, and the way to the others.
  public func prefix(_ count: Int) -> WaitingPage {
    guard count < agents.count else { return self }
    let kept = Array(agents.prefix(count))
    return WaitingPage(agents: kept, next: kept.last?.cursor)
  }
}

/// What the rights to start need from persistence.
public protocol StartRuleStore {
  /// Answers the id of the live rule of this agent, source and kind, and makes it only when there is
  /// none. A new rule counts the letters stored after this moment.
  ///
  /// - Throws: ``IdentityError/principalDisabled`` when the agent or a principal source is not
  ///   enabled: a rule must not wait for a principal to be enabled again.
  func add(agent: PrincipalID, source: StartSource, kind: StartKind, at instant: Date) throws
    -> Int64
  /// Revoking a revoked rule changes nothing.
  func revoke(id: Int64, at instant: Date) throws
  /// Every rule, revoked ones too, or with `agent` only those of that agent.
  func rules(agent: PrincipalID?) throws -> [StartRule]
  func hasPrincipals(inFamily family: String) throws -> Bool
  /// The enabled agents that have pending letters under a live rule, in the order of their oldest
  /// such letter, from the one after `cursor`. A letter that can never count again is left out: one
  /// a start of the agent has seen, one out of reach by its depth, or one with a used-up root.
  func waiting(after cursor: StartCursor?, limit: Int, within reach: StartReach) throws
    -> [WaitingAgent]
}

/// The owner's rules of who may be started by whose letters. Owner only.
public struct StartRuleService {
  private let rules: any StartRuleStore
  private let principals: any PrincipalDirectory
  private let authenticator: any Authenticating
  private let settings: SettingsService
  private let clock: any WallClock

  public init(
    rules: any StartRuleStore, principals: any PrincipalDirectory,
    authenticator: any Authenticating, settings: SettingsService, clock: any WallClock
  ) {
    self.settings = settings
    self.rules = rules
    self.principals = principals
    self.authenticator = authenticator
    self.clock = clock
  }

  /// The kind arrives as text, so that an unknown one is refused with its own reason.
  public func allow(
    agent: PrincipalID, source: StartSource, kind: String, ownerToken: CredentialToken
  ) throws -> Int64 {
    try requireOwner(ownerToken)
    guard let kind = StartKind(rawValue: kind) else { throw StartRuleError.unsupportedKind(kind) }
    try requirePrincipal(agent)
    switch source {
    case .principal(let id):
      guard id != agent else { throw StartRuleError.ownSource }
      try requirePrincipal(id)
    case .family(let family):
      guard try rules.hasPrincipals(inFamily: family) else {
        throw IdentityError.unknownFamily(family)
      }
    }
    return try rules.add(agent: agent, source: source, kind: kind, at: clock.now())
  }

  public func disallow(id: Int64, ownerToken: CredentialToken) throws {
    try requireOwner(ownerToken)
    guard try rules.rules(agent: nil).contains(where: { $0.id == id }) else {
      throw StartRuleError.unknownRule(id)
    }
    try rules.revoke(id: id, at: clock.now())
  }

  public func list(agent: PrincipalID?, ownerToken: CredentialToken) throws -> [StartRule] {
    try requireOwner(ownerToken)
    if let agent { try requirePrincipal(agent) }
    return try rules.rules(agent: agent)
  }

  /// Who waits under a right to start. The starter only: it is all the starter may read.
  public func waiting(starterToken: CredentialToken, after cursor: StartCursor?, limit: Int?) throws
    -> WaitingPage
  {
    guard case .starter = try authenticator.authenticate(starterToken) else {
      throw IdentityError.starterCredentialRequired
    }
    guard case .integer(let configured) = try settings.serviceValue(of: "messaging.page_size"),
      let maximum = Int(exactly: configured)
    else { throw MessagingError.invalidSetting(key: "messaging.page_size") }
    let size = limit ?? maximum
    guard size >= 1, size <= maximum else { throw MessagingError.invalidPageLimit(size) }
    // One more than the page tells whether there is a next one.
    let reach = StartReach(
      depth: try setting("limits.starts.depth"), root: try setting("limits.starts.root"))
    let found = try rules.waiting(after: cursor, limit: size + 1, within: reach)
    let page = Array(found.prefix(size))
    return WaitingPage(agents: page, next: found.count > size ? page.last?.cursor : nil)
  }

  private func setting(_ key: String) throws -> Int {
    guard case .integer(let configured) = try settings.serviceValue(of: key),
      let number = Int(exactly: configured), number >= 0
    else { throw MessagingError.invalidSetting(key: key) }
    return number
  }

  private func requirePrincipal(_ id: PrincipalID) throws {
    guard try principals.principal(id: id) != nil else { throw IdentityError.unknownPrincipal(id) }
  }

  private func requireOwner(_ token: CredentialToken) throws {
    guard case .owner = try authenticator.authenticate(token) else {
      throw IdentityError.ownerCredentialRequired
    }
  }
}
