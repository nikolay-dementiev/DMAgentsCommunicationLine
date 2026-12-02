import CommunicationLineDomain
import Foundation

/// What the settings use cases need from persistence.
public protocol SettingsStore {
  /// The stored value of `key` in each scope that applies to the given family and principal.
  func storedValues(key: String, family: String?, principal: String?) throws -> StoredSettingValues

  /// Replaces the value at `address` and appends the audit record in one transaction.
  func apply(
    _ value: SettingValue, to address: SettingAddress, actor: String, at instant: Date
  ) throws -> SettingAuditRecord

  /// The audit records of `key`, oldest first.
  func auditRecords(key: String) throws -> [SettingAuditRecord]

  /// One page of the whole audit trail, oldest first, after the record `after`; only the records of
  /// `key` when one is given. `next` is the id to pass as `after` when more records follow.
  func auditPage(key: String?, after: Int64?, limit: Int) throws -> SettingAuditPage

  /// Every stored value of every key and scope, ordered by key, scope and subject. For the owner
  /// only: it reads rows of every family and principal.
  func storedRows() throws -> [StoredSettingRow]
}

/// One stored value with the address it is stored at; `subject` is nil for the global scope.
public struct StoredSettingRow: Equatable, Sendable {
  public let key: String
  public let scope: SettingScope
  public let subject: String?
  public let value: SettingValue

  public init(key: String, scope: SettingScope, subject: String?, value: SettingValue) {
    self.key = key
    self.scope = scope
    self.subject = subject
    self.value = value
  }
}

/// One audit record with the id that orders the trail and serves as its cursor.
public struct SettingAuditEntry: Equatable, Sendable {
  public let id: Int64
  public let record: SettingAuditRecord

  public init(id: Int64, record: SettingAuditRecord) {
    self.id = id
    self.record = record
  }
}

public struct SettingAuditPage: Equatable, Sendable {
  public let entries: [SettingAuditEntry]
  /// Pass it as `after` to get the next page; nil after the last one.
  public let next: Int64?

  public init(entries: [SettingAuditEntry], next: Int64?) {
    self.entries = entries
    self.next = next
  }
}
