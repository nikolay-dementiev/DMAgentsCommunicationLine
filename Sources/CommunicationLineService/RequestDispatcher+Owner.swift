import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineWire
import Foundation

extension RequestDispatcher {
  /// Without a token this issues the first owner credential; with the current one it replaces it.
  func issueOwnerCredential(replacing current: CredentialToken?) throws -> WireValue {
    .object(["token": .string(try identity.issueOwnerCredential(replacing: current).encoded)])
  }

  func performOwner(_ operation: Operation, token: CredentialToken, arguments: Arguments) throws
    -> WireValue
  {
    switch operation {
    case .principalCreate:
      return WireMapping.principal(
        try identity.createPrincipal(
          family: try arguments.string("family"), role: try arguments.optionalString("role"),
          displayName: try arguments.string("name"), ownerToken: token))
    case .principalDisable:
      try identity.disablePrincipal(
        PrincipalID(try arguments.string("principal")), ownerToken: token)
      return .object([:])
    case .principalEnable:
      try identity.enablePrincipal(
        PrincipalID(try arguments.string("principal")), ownerToken: token)
      return .object([:])
    case .principalList:
      let listed = try directory.principals(
        family: try arguments.optionalString("family"), ownerToken: token)
      return .object(["principals": .array(listed.map(WireMapping.listing))])
    case .credentialIssue:
      let issued = try identity.issueCredential(
        for: PrincipalID(try arguments.string("principal")), ownerToken: token)
      return .object(["token": .string(issued.encoded)])
    case .observerIssue:
      return .object([
        "token": .string(try identity.issueObserverCredential(ownerToken: token).encoded)
      ])
    case .observerRevoke:
      try identity.revokeObserverCredential(ownerToken: token)
      return .object([:])
    case .starterIssue:
      return .object([
        "token": .string(try identity.issueStarterCredential(ownerToken: token).encoded)
      ])
    case .starterRevoke:
      try identity.revokeStarterCredential(ownerToken: token)
      return .object([:])
    case .ruleAdd:
      try rights.allowSending(
        from: try arguments.string("from"), to: try arguments.string("to"), ownerToken: token)
      return .object([:])
    case .ruleRemove:
      try rights.removeSendRule(
        from: try arguments.string("from"), to: try arguments.string("to"), ownerToken: token)
      return .object([:])
    case .ruleList:
      return .object([
        "rules": .array(
          try rights.sendRules(
            family: try arguments.optionalString("family"), ownerToken: token
          ).map(WireMapping.rule))
      ])
    case .startRuleAdd, .startRuleRemove, .startRuleList:
      return try performStartRule(operation, token: token, arguments: arguments)
    case .grantAdd, .grantRevoke, .grantList:
      return try performGrant(operation, token: token, arguments: arguments)
    case .settingList:
      return WireMapping.settingList(try settings.listing(token: token))
    case .settingAudit:
      return WireMapping.settingAuditPage(
        try settings.auditPage(
          key: try arguments.optionalString("key"), after: try arguments.optionalInteger("after"),
          limit: try arguments.optionalInteger("limit").map { Int(clamping: $0) },
          ownerToken: token))
    case .settingGet, .settingSet:
      return try performSetting(operation, token: token, arguments: arguments)
    default:
      throw RequestError.badRequest("not an owner operation")
    }
  }

  private func performStartRule(
    _ operation: Operation, token: CredentialToken, arguments: Arguments
  )
    throws -> WireValue
  {
    switch operation {
    case .startRuleAdd:
      let principal = try arguments.optionalString("source_principal")
      let family = try arguments.optionalString("source_family")
      let source: StartSource
      switch (principal, family) {
      case (let id?, nil): source = .principal(PrincipalID(id))
      case (nil, let name?): source = .family(name)
      default:
        throw RequestError.badRequest("give one of source_principal and source_family")
      }
      let id = try startRules.allow(
        agent: PrincipalID(try arguments.string("agent")), source: source,
        kind: try arguments.string("kind"), ownerToken: token)
      return .object(["id": .integer(id)])
    case .startRuleRemove:
      try startRules.disallow(id: try arguments.integer("id"), ownerToken: token)
      return .object([:])
    case .startRuleList:
      let rules = try startRules.list(
        agent: try arguments.optionalString("agent").map { PrincipalID($0) }, ownerToken: token)
      return try listPage(
        "rules", rules.map { ($0.id, WireMapping.startRule($0)) }, arguments: arguments)
    default:
      throw RequestError.badRequest("not a start rule operation")
    }
  }

  private func performGrant(_ operation: Operation, token: CredentialToken, arguments: Arguments)
    throws -> WireValue
  {
    switch operation {
    case .grantAdd:
      let reader: GrantReader
      switch try arguments.string("reader_kind") {
      case "principal": reader = .principal(PrincipalID(try arguments.string("reader")))
      case "family": reader = .family(try arguments.string("reader"))
      default: throw RequestError.badRequest("reader_kind must be principal or family")
      }
      let target: GrantTarget
      switch try arguments.string("target_kind") {
      case "principal": target = .principal(PrincipalID(try arguments.string("target")))
      case "family": target = .family(try arguments.string("target"))
      case "global": target = .global
      default: throw RequestError.badRequest("target_kind must be principal, family or global")
      }
      let expiry = try arguments.optionalInteger("expires_at_ms").map {
        Date(timeIntervalSince1970: Double($0) / 1000)
      }
      let id = try rights.addReadGrant(
        reader: reader, target: target, expiresAt: expiry, ownerToken: token)
      return .object(["id": .integer(id)])
    case .grantRevoke:
      try rights.revokeReadGrant(id: try arguments.integer("id"), ownerToken: token)
      return .object([:])
    default:
      let grants = try rights.readGrants(ownerToken: token)
      return try listPage(
        "grants", grants.map { ($0.id, WireMapping.grant($0)) }, arguments: arguments)
    }
  }

  private func performSetting(_ operation: Operation, token: CredentialToken, arguments: Arguments)
    throws -> WireValue
  {
    let key = try arguments.string("key")
    if operation == .settingGet {
      let value = try settings.effectiveValue(of: key, token: token)
      return .object(["key": .string(key), "value": WireMapping.settingValue(value)])
    }
    guard let scope = SettingScope(rawValue: try arguments.optionalString("scope") ?? "global")
    else {
      throw RequestError.badRequest("scope must be global, family or principal")
    }
    let address = SettingAddress(
      key: key, scope: scope, subject: try arguments.optionalString("subject"))
    _ = try settings.change(
      address, to: try WireMapping.settingValue(from: arguments.values["value"]), ownerToken: token)
    return .object(["key": .string(key)])
  }
}
