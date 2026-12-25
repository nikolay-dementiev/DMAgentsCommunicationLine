import CommunicationLineDomain
import Foundation

/// Why a settings request was refused. Nothing is stored when one of these is thrown.
public enum SettingsServiceError: Error, Equatable {
  case unknownKey(String)
  case scopeNotAllowed(key: String, scope: SettingScope)
  case subjectRequired(SettingScope)
  case subjectNotAllowed(SettingScope)
  case invalidValue(key: String, reason: SettingValueError)
}

/// Reads the effective value of a setting for the caller a token belongs to.
public protocol SettingsReading {
  func effectiveValue(of key: String, token: CredentialToken) throws -> SettingValue
}

extension SettingsService: SettingsReading {}

/// Reads effective settings and applies audited changes.
public struct SettingsService {
  /// The actor recorded in the audit trail for every change: only the owner may change settings.
  public static let ownerActor = "owner"

  private let catalog: SettingsCatalog
  private let store: any SettingsStore
  private let clock: any WallClock
  private let authenticator: any Authenticating

  public init(
    catalog: SettingsCatalog, store: any SettingsStore, clock: any WallClock,
    authenticator: any Authenticating
  ) {
    self.catalog = catalog
    self.store = store
    self.clock = clock
    self.authenticator = authenticator
  }

  /// The value that applies to the caller the token belongs to: that principal, its family, global,
  /// then the default. The owner sees global values and defaults.
  public func effectiveValue(of key: String, token: CredentialToken) throws -> SettingValue {
    let reader = try reader(for: token)
    return try resolved(definition(for: key), reader: reader).value
  }

  /// Every catalog key with the value that applies to the caller and where it comes from, in
  /// catalog order. It resolves through the same function as `effectiveValue`. A principal's
  /// answer is built from its own rows only; the owner also gets every stored row of every scope.
  public func listing(token: CredentialToken) throws -> [SettingListEntry] {
    let reader = try reader(for: token)
    let rows = reader.isOwner ? try store.storedRows() : nil
    return try catalog.definitions.map { definition in
      let resolved = try resolved(definition, reader: reader)
      return SettingListEntry(
        definition: definition, value: resolved.value, source: resolved.source,
        stored: rows.map { $0.filter { $0.key == definition.key } })
    }
  }

  /// The value that applies to one principal: its own row, its family's, global, then the default.
  /// For the service's own reports, where the principal is not the caller.
  public func value(of key: String, family: String, principal: PrincipalID) throws -> SettingValue {
    let definition = try definition(for: key)
    let stored = try store.storedValues(key: key, family: family, principal: principal.rawValue)
    return definition.effectiveValue(
      principal: stored.principal, family: stored.family, global: stored.global)
  }

  /// The global value of a setting, for the service's own work (cleanup, limits) where no caller's
  /// token exists. It never looks at family or principal rows.
  public func serviceValue(of key: String) throws -> SettingValue {
    let definition = try definition(for: key)
    let stored = try store.storedValues(key: key, family: nil, principal: nil)
    return definition.effectiveValue(principal: nil, family: nil, global: stored.global)
  }

  /// Validates a change against the catalog and applies it with an audit record. Only the owner's
  /// token is accepted; the owner is the audited actor.
  public func change(
    _ address: SettingAddress, to value: SettingValue, ownerToken: CredentialToken
  ) throws -> SettingAuditRecord {
    try requireOwner(ownerToken)
    let definition = try definition(for: address.key)
    guard definition.scopes.contains(address.scope) else {
      throw SettingsServiceError.scopeNotAllowed(key: address.key, scope: address.scope)
    }
    let hasSubject = !(address.subject ?? "").isEmpty
    if address.scope == .global, address.subject != nil {
      throw SettingsServiceError.subjectNotAllowed(address.scope)
    }
    if address.scope != .global, !hasSubject {
      throw SettingsServiceError.subjectRequired(address.scope)
    }
    do {
      try definition.validate(value)
    } catch let reason as SettingValueError {
      throw SettingsServiceError.invalidValue(key: address.key, reason: reason)
    }
    return try store.apply(value, to: address, actor: Self.ownerActor, at: clock.now())
  }

  public func auditTrail(of key: String, ownerToken: CredentialToken) throws
    -> [SettingAuditRecord]
  {
    try requireOwner(ownerToken)
    _ = try definition(for: key)
    return try store.auditRecords(key: key)
  }

  private struct Reader {
    let family: String?
    let principal: String?
    let isOwner: Bool
  }

  /// Settings are the owner's and the agents' to read; an observer reads health and nothing else.
  private func reader(for token: CredentialToken) throws -> Reader {
    switch try authenticator.authenticate(token) {
    case .observer, .starter: throw IdentityError.ownerCredentialRequired
    case .owner: return Reader(family: nil, principal: nil, isOwner: true)
    case .principal(let caller):
      return Reader(family: caller.family, principal: caller.id.rawValue, isOwner: false)
    }
  }

  private func resolved(_ definition: SettingDefinition, reader: Reader) throws -> ResolvedSetting {
    let stored = try store.storedValues(
      key: definition.key, family: reader.family, principal: reader.principal)
    return definition.resolve(
      principal: stored.principal, family: stored.family, global: stored.global)
  }

  /// One page of the audit trail, oldest first. Owner only. The page size is `messaging.page_size`
  /// unless the caller asks for fewer. A key, when given, must be in the catalog.
  public func auditPage(key: String?, after: Int64?, limit: Int?, ownerToken: CredentialToken)
    throws
    -> SettingAuditPage
  {
    try requireOwner(ownerToken)
    if let key { _ = try definition(for: key) }
    guard
      case .integer(let configured) = try effectiveValue(
        of: "messaging.page_size", token: ownerToken), let maximum = Int(exactly: configured)
    else { throw MessagingError.invalidSetting(key: "messaging.page_size") }
    let size = limit ?? maximum
    guard size >= 1, size <= maximum else { throw MessagingError.invalidPageLimit(size) }
    return try store.auditPage(key: key, after: after, limit: size)
  }

  private func requireOwner(_ token: CredentialToken) throws {
    guard case .owner = try authenticator.authenticate(token) else {
      throw IdentityError.ownerCredentialRequired
    }
  }

  private func definition(for key: String) throws -> SettingDefinition {
    guard let definition = catalog.definition(for: key) else {
      throw SettingsServiceError.unknownKey(key)
    }
    return definition
  }
}

/// One key of the catalog as the caller sees it. `stored` is the owner's list of stored rows of
/// the key and is nil for a principal.
public struct SettingListEntry: Equatable, Sendable {
  public let definition: SettingDefinition
  public let value: SettingValue
  public let source: SettingSource
  public let stored: [StoredSettingRow]?

  public init(
    definition: SettingDefinition, value: SettingValue, source: SettingSource,
    stored: [StoredSettingRow]?
  ) {
    self.definition = definition
    self.value = value
    self.source = source
    self.stored = stored
  }
}
