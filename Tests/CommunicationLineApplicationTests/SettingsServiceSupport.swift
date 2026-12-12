import CommunicationLineApplication
import CommunicationLineDomain
import Foundation

struct FixedClock: WallClock {
  let instant: Date
  func now() -> Date { instant }
}

/// Records what the service asks of the store and answers with canned values.
final class SpySettingsStore: SettingsStore {
  var stored = StoredSettingValues(principal: nil, family: nil, global: nil)
  private(set) var lookups: [(key: String, family: String?, principal: String?)] = []
  var rows: [StoredSettingRow] = []
  private(set) var rowReads = 0
  var auditResult = SettingAuditPage(entries: [], next: nil)
  private(set) var auditReads: [(key: String?, after: Int64?, limit: Int)] = []
  private(set) var applied:
    [(address: SettingAddress, value: SettingValue, actor: String, at: Date)] =
      []

  func storedValues(key: String, family: String?, principal: String?) throws -> StoredSettingValues
  {
    lookups.append((key, family, principal))
    return stored
  }

  func apply(
    _ value: SettingValue, to address: SettingAddress, actor: String, at instant: Date
  ) throws -> SettingAuditRecord {
    applied.append((address, value, actor, instant))
    return SettingAuditRecord(
      at: instant, actor: actor, address: address, oldValue: nil, newValue: value)
  }

  func auditRecords(key: String) throws -> [SettingAuditRecord] { [] }

  func auditPage(key: String?, after: Int64?, limit: Int) throws -> SettingAuditPage {
    auditReads.append((key, after, limit))
    return auditResult
  }

  func storedRows() throws -> [StoredSettingRow] {
    rowReads += 1
    return rows
  }
}

/// Answers every authentication with a canned result and remembers what was presented.
final class StubAuthenticator: Authenticating {
  var result: Result<AuthenticatedActor, IdentityError> = .success(.owner)
  private(set) var presented: [String] = []

  func authenticate(_ token: CredentialToken) throws -> AuthenticatedActor {
    presented.append(token.encoded)
    return try result.get()
  }
}

let sampleToken = CredentialToken(bytes: [UInt8](repeating: 1, count: 32))!

let agentPrincipal = Principal(
  id: PrincipalID("p"), family: "f", role: "agent", displayName: "agent p", isEnabled: true)

let demoCatalogJSON = Data(
  #"""
  {"settings":[
    {"key":"demo.limit","type":"integer","default":5,"range":{"min":1,"max":10},
     "scopes":["global","family","principal"],"description":"A demo limit."},
    {"key":"demo.budget","type":"bytes","default":100,"range":{"min":1},
     "scopes":["global"],"description":"A demo budget."}
  ]}
  """#.utf8)
