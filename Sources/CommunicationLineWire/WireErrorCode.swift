/// The coarse kind of a failure. A client maps a class, not a single code, to its own exit status.
public enum WireErrorClass: String, Sendable, Equatable {
  case request
  case authentication
  case permission
  case notFound
  case invalidInput
  case `internal`
}

/// The stable, machine-readable reason of a failed request.
public enum WireErrorCode: String, Sendable, Codable, CaseIterable {
  case badRequest = "bad_request"
  case frameTooLarge = "frame_too_large"
  case tokenRequired = "token_required"
  case unknownToken = "unknown_token"
  case tokenRevoked = "token_revoked"
  case principalDisabled = "principal_disabled"
  case ownerRequired = "owner_required"
  case agentRequired = "agent_required"
  case unknownPrincipal = "unknown_principal"
  case unknownFamily = "unknown_family"
  case unknownRecipient = "unknown_recipient"
  case recipientRefused = "recipient_refused"
  case messageUnavailable = "message_unavailable"
  case unknownGrant = "unknown_grant"
  case unknownKey = "unknown_key"
  case invalidName = "invalid_name"
  case invalidRule = "invalid_rule"
  case invalidPageLimit = "invalid_page_limit"
  case invalidSetting = "invalid_setting"
  case noRecipients = "no_recipients"
  case tooManyRecipients = "too_many_recipients"
  case recipientInboxFull = "recipient_inbox_full"
  case tooManyWaiters = "too_many_waiters"
  case tooManyConnections = "too_many_connections"
  case storageFull = "storage_full"
  case subjectTooLarge = "subject_too_large"
  case bodyTooLarge = "body_too_large"
  case expiryInThePast = "expiry_in_the_past"
  case scopeNotAllowed = "scope_not_allowed"
  case subjectRequired = "subject_required"
  case subjectNotAllowed = "subject_not_allowed"
  case invalidValue = "invalid_value"
  case duplicateMailID = "duplicate_mail_id"
  case invalidMailID = "invalid_mail_id"
  case positionUnknown = "position_unknown"
  case tooManyFollowers = "too_many_followers"
  case unsupportedStartKind = "unsupported_start_kind"
  case unknownStartRule = "unknown_start_rule"
  case starterRequired = "starter_required"
  case unknownStart = "unknown_start"
  case startEnded = "start_ended"
  case `internal` = "internal"

  public var errorClass: WireErrorClass {
    switch self {
    case .badRequest, .frameTooLarge, .recipientInboxFull, .tooManyWaiters, .tooManyConnections,
      .storageFull, .tooManyFollowers:
      return .request
    case .tokenRequired, .unknownToken, .tokenRevoked, .principalDisabled: return .authentication
    case .ownerRequired, .agentRequired, .starterRequired, .recipientRefused: return .permission
    case .unknownPrincipal, .unknownFamily, .unknownRecipient, .messageUnavailable, .unknownGrant,
      .unknownKey, .unknownStartRule, .unknownStart:
      return .notFound
    case .invalidName, .invalidRule, .invalidPageLimit, .invalidSetting, .noRecipients,
      .tooManyRecipients, .subjectTooLarge, .bodyTooLarge, .expiryInThePast, .scopeNotAllowed,
      .subjectRequired,
      .subjectNotAllowed, .invalidValue, .duplicateMailID, .invalidMailID, .positionUnknown,
      .unsupportedStartKind, .startEnded:
      return .invalidInput
    case .internal: return .internal
    }
  }
}
