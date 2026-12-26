import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineWire

/// Turns every error a service can throw into a typed failure. Anything not listed is `internal`,
/// reported to the reporter and answered without its detail.
public enum ErrorMapping {
  public static func response(
    for error: any Error, operation: String, reporter: any FailureReporter
  ) -> WireResponse {
    if let known = known(error) {
      return .failure(code: known.code, message: known.message)
    }
    reporter.report(error, operation: operation)
    return .failure(code: .internal, message: "the service failed to handle the request")
  }

  private static func known(_ error: any Error) -> (code: WireErrorCode, message: String)? {
    switch error {
    case let error as RequestError: return request(error)
    case let error as IdentityError: return identity(error)
    case let error as RightsError: return rights(error)
    case let error as StartRuleError: return startRule(error)
    case let error as StartReportError: return startReport(error)
    case let error as MessagingError: return messaging(error)
    case let error as MessageError: return message(error)
    case let error as SettingsServiceError: return settings(error)
    case let error as CleanupError: return cleanup(error)
    case let error as EventsError: return events(error)
    case PresenceError.invalid(let reason): return (.badRequest, reason)
    default: return nil
    }
  }

  private static func events(_ error: EventsError) -> (WireErrorCode, String) {
    switch error {
    case .positionUnknown(let requested, let head):
      return (
        .positionUnknown,
        "position \(requested) is above the highest position the store gave, \(head): the store was replaced or restored"
      )
    case .tooManyFollowers: return (.tooManyFollowers, "too many runs follow the event stream")
    case .invalidRun:
      return (.badRequest, "run must be 1 to 64 letters, digits, hyphens or underscores")
    case .frameTooLarge(let position, let limit):
      return (
        .frameTooLarge,
        "the event at position \(position) does not fit one frame of \(limit) bytes: raise service.frame_max above \(limit) to read it"
      )
    }
  }

  private static func cleanup(_ error: CleanupError) -> (WireErrorCode, String) {
    switch error {
    case .invalidSetting(let key): return (.invalidSetting, "the setting \(key) is not usable")
    }
  }

  private static func request(_ error: RequestError) -> (WireErrorCode, String) {
    switch error {
    case .badRequest(let reason): return (.badRequest, reason)
    case .tokenRequired: return (.tokenRequired, "the request carries no token")
    }
  }

  private static func identity(_ error: IdentityError) -> (WireErrorCode, String)? {
    switch error {
    case .unknownToken: return (.unknownToken, "the token is not known")
    case .tokenRevoked: return (.tokenRevoked, "the token was revoked")
    case .principalDisabled: return (.principalDisabled, "the principal is disabled")
    case .ownerCredentialRequired: return (.ownerRequired, "the owner token is required")
    case .principalCredentialRequired: return (.agentRequired, "a principal token is required")
    case .starterCredentialRequired: return (.starterRequired, "the starter token is required")
    case .unknownPrincipal(let id): return (.unknownPrincipal, "no principal \(id.rawValue)")
    case .unknownFamily(let family): return (.unknownFamily, "no principal in family \(family)")
    case .invalidName(let field): return (.invalidName, "\(field) must not be blank")
    case .invalidCharacters(let field, let found):
      return (.invalidName, "\(field) \(DisplayNameRule.refusal(found: found))")
    case .invalidRandomOutput: return nil
    }
  }

  private static func rights(_ error: RightsError) -> (WireErrorCode, String) {
    switch error {
    case .invalidRule: return (.invalidRule, "the rule or grant is not valid")
    case .expiryInThePast: return (.expiryInThePast, "the expiry is not in the future")
    case .unknownGrant(let id): return (.unknownGrant, "no grant \(id)")
    }
  }

  private static func startReport(_ error: StartReportError) -> (WireErrorCode, String) {
    switch error {
    case .unknownStart(let id): return (.unknownStart, "no start \(id)")
    case .ended(let id): return (.startEnded, "the start \(id) has ended")
    case .alreadyPosted(let id): return (.badRequest, "the start \(id) was already posted")
    }
  }

  private static func startRule(_ error: StartRuleError) -> (WireErrorCode, String) {
    switch error {
    case .unsupportedKind(let kind):
      return (.unsupportedStartKind, "the kind of start \(kind) is not supported")
    case .ownSource: return (.invalidRule, "an agent cannot be started by its own letters")
    case .unknownRule(let id): return (.unknownStartRule, "no start rule \(id)")
    }
  }

  private static func messaging(_ error: MessagingError) -> (WireErrorCode, String) {
    switch error {
    case .unknownRecipient(let id): return (.unknownRecipient, "no principal \(id.rawValue)")
    case .recipientRefused(let id):
      return (.recipientRefused, "sending to \(id.rawValue) is refused")
    case .messageUnavailable(let id): return (.messageUnavailable, "no message \(id.rawValue)")
    case .invalidSetting(let key): return (.invalidSetting, "the setting \(key) is not usable")
    case .invalidPageLimit(let limit): return (.invalidPageLimit, "page limit \(limit)")
    case .recipientInboxFull(let id, let limit):
      return (.recipientInboxFull, "\(id.rawValue) already has \(limit) pending messages")
    case .tooManyWaiters: return (.tooManyWaiters, "too many waits are parked")
    case .storageFull:
      return (.storageFull, "the store is full: new mail is refused until space is freed")
    case .duplicateMailID(let mailID):
      return (
        .duplicateMailID, "you already used the Mail-Id \(mailID.rawValue) for a stored message"
      )
    }
  }

  private static func message(_ error: MessageError) -> (WireErrorCode, String) {
    switch error {
    case .noRecipients: return (.noRecipients, "a message needs a recipient")
    case .tooManyRecipients(let limit, let actual):
      return (.tooManyRecipients, "\(actual) recipients, the limit is \(limit)")
    case .subjectTooLarge(let limit, let actual):
      return (.subjectTooLarge, "subject is \(actual) bytes, the limit is \(limit)")
    case .bodyTooLarge(let limit, let actual):
      return (.bodyTooLarge, "body is \(actual) bytes, the limit is \(limit)")
    case .invalidMailID:
      return (
        .invalidMailID,
        "the Mail-Id must be a UUID such as 123e4567-e89b-12d3-a456-426614174000"
      )
    }
  }

  private static func settings(_ error: SettingsServiceError) -> (WireErrorCode, String) {
    switch error {
    case .unknownKey(let key): return (.unknownKey, "no setting \(key)")
    case .scopeNotAllowed(let key, let scope):
      return (.scopeNotAllowed, "\(key) cannot be set in the \(scope.rawValue) scope")
    case .subjectRequired(let scope):
      return (.subjectRequired, "the \(scope.rawValue) scope needs a subject")
    case .subjectNotAllowed(let scope):
      return (.subjectNotAllowed, "the \(scope.rawValue) scope takes no subject")
    case .invalidValue(let key, _): return (.invalidValue, "the value is not valid for \(key)")
    }
  }
}
