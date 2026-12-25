import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineWire
import Foundation

/// The operations of the protocol. The raw values are the names on the wire.
enum Operation: String, CaseIterable {
  case send, inbox, read, acknowledge, wait, events
  case presenceReport = "presence.report"
  case ownerCredential = "owner.credential"
  case principalCreate = "principal.create"
  case principalDisable = "principal.disable"
  case principalEnable = "principal.enable"
  case principalList = "principal.list"
  case credentialIssue = "credential.issue"
  case observerIssue = "observer.issue"
  case observerRevoke = "observer.revoke"
  case starterIssue = "starter.issue"
  case starterRevoke = "starter.revoke"
  case startRuleAdd = "start_rule.add"
  case startRuleRemove = "start_rule.remove"
  case startRuleList = "start_rule.list"
  case startWaiting = "start.waiting"
  case startReserve = "start.reserve"
  case startReport = "start.report"
  case startList = "start.list"
  case grantAdd = "grant.add"
  case grantRevoke = "grant.revoke"
  case grantList = "grant.list"
  case ruleAdd = "rule.add"
  case ruleRemove = "rule.remove"
  case ruleList = "rule.list"
  case settingGet = "setting.get"
  case settingSet = "setting.set"
  case settingList = "setting.list"
  case settingAudit = "setting.audit"
  case activityList = "activity.list"
  case health
  case healthCleanup = "health.cleanup"
  case whoami
}

extension Operation {
  /// Who may call the operation, once. `whoami` lists these for the caller, and a test checks the
  /// table against what the service really refuses. The switch is exhaustive, so a new operation
  /// cannot be added without saying who may call it.
  var callers: Set<CallerKind> {
    switch self {
    case .send, .inbox, .read, .acknowledge, .wait, .events, .presenceReport: return [.principal]
    case .settingGet, .settingList: return [.owner, .principal]
    case .health, .principalList: return [.owner, .observer]
    case .startWaiting, .startReserve, .startReport: return [.starter]
    case .startList: return [.owner, .observer, .starter]
    case .whoami: return [.owner, .observer, .starter, .principal]
    case .ownerCredential, .principalCreate, .principalDisable, .principalEnable,
      .credentialIssue, .observerIssue, .observerRevoke, .starterIssue, .starterRevoke, .grantAdd,
      .grantRevoke, .grantList, .startRuleAdd, .startRuleRemove, .startRuleList,
      .ruleAdd, .ruleRemove, .ruleList, .settingSet, .settingAudit, .activityList, .healthCleanup:
      return [.owner]
    }
  }

  /// The names of the operations `kind` may call, sorted.
  static func names(for kind: CallerKind) -> [String] {
    allCases.filter { $0.callers.contains(kind) }.map(\.rawValue).sorted()
  }
}

/// Serves one request at a time against the services. It never throws: every failure is a typed
/// response. A `wait` blocks the calling thread until mail arrives or its time runs out.
public struct RequestDispatcher: @unchecked Sendable {
  // The services hold stores whose database is serialized by its own lock, and the arrival is
  // synchronized, so one dispatcher may serve several threads.
  let identity: IdentityService
  let rights: RightsService
  let settings: SettingsService
  let messages: MessageService
  let activity: ActivityService
  let cleanup: CleanupRunner
  let health: HealthService
  let directory: DirectoryService
  let caller: CallerService
  let presence: PresenceService
  let follow: EventFollowService
  let startRules: StartRuleService
  let starts: StartAdmissionService
  let endings: StartEndingService
  let startList: StartListService
  /// The largest frame the service writes; an `events` answer is cut to fit it.
  let frameMaximum: Int
  private let transactions: any TransactionRunner
  let reporter: any FailureReporter

  init(
    identity: IdentityService, rights: RightsService, settings: SettingsService,
    messages: MessageService, activity: ActivityService, cleanup: CleanupRunner,
    health: HealthService, directory: DirectoryService, caller: CallerService,
    presence: PresenceService, follow: EventFollowService, startRules: StartRuleService,
    starts: StartAdmissionService, endings: StartEndingService, startList: StartListService,
    frameMaximum: Int,
    transactions: any TransactionRunner, reporter: any FailureReporter
  ) {
    self.frameMaximum = frameMaximum
    self.follow = follow
    self.startRules = startRules
    self.starts = starts
    self.endings = endings
    self.startList = startList
    self.directory = directory
    self.caller = caller
    self.presence = presence
    self.identity = identity
    self.rights = rights
    self.settings = settings
    self.messages = messages
    self.activity = activity
    self.cleanup = cleanup
    self.health = health
    self.transactions = transactions
    self.reporter = reporter
  }

  /// Every request leaves one activity record. For an ordinary request the record is written in
  /// the transaction of its effect, so neither exists without the other; a refused or failed request
  /// rolls back and is recorded afterwards. A `wait` parks, so it never holds a transaction: it is
  /// recorded when it ends. The owner's cleanup commits its deletions in a transaction of its own
  /// and is recorded afterwards, for the same reason as a wait: its work is real whether or not the
  /// record can be written. When such a record cannot be written the failure is reported and the
  /// request still succeeds.
  public func handle(_ request: WireRequest, cancellation: WaitCancellation? = nil)
    -> WireResponse
  {
    let operation = Operation(rawValue: request.operation)
    let name = operation?.rawValue ?? "unknown"
    let arguments = Arguments(values: request.arguments)
    do {
      guard let operation else {
        throw RequestError.badRequest("unknown operation \(request.operation)")
      }
      let result: WireValue
      if operation == .wait {
        let actor = try actor(of: request)
        result = try perform(
          operation, request: request, arguments: arguments, cancellation: cancellation)
        recordOutcomeOfFinishedWork(actor: actor, operation: operation)
      } else if operation == .events {
        // Like a wait it may park, so it never holds a transaction. Only a request that starts a
        // run that follows is recorded: a page is not an event of its own, and the run is.
        let actor = try actor(of: request)
        let outcome = try performEvents(
          token: try token(of: request), arguments: arguments,
          cancellation: cancellation ?? WaitCancellation())
        // The page is already fitted: a page that cannot be sent is a refusal, not also an ok.
        if outcome.startedRun { recordOutcomeOfFinishedWork(actor: actor, operation: operation) }
        result = WireMapping.eventPage(outcome.page)
      } else if operation == .healthCleanup {
        // Not inside a transaction of the request: cleanup commits on its own and records itself.
        result = try perform(operation, request: request, arguments: arguments)
      } else {
        result = try transactions.atomically {
          let actor = try actor(of: request)
          let value = try perform(operation, request: request, arguments: arguments)
          try activity.record(
            actor: actor, operation: name, outcome: "ok",
            targets: activityTargets(operation, arguments: arguments, result: value))
          return value
        }
      }
      return .success(result)
    } catch {
      let response = ErrorMapping.response(
        for: error, operation: request.operation, reporter: reporter)
      recordFailure(of: request, as: name, response: response)
      return response
    }
  }

  /// Records a request whose work has already happened and cannot be undone by a failed record.
  private func recordOutcomeOfFinishedWork(actor: ActivityActor, operation: Operation) {
    do {
      try activity.record(actor: actor, operation: operation.rawValue, outcome: "ok", targets: [])
    } catch {
      reporter.report(error, operation: "record activity")
    }
  }

  private func recordFailure(of request: WireRequest, as name: String, response: WireResponse) {
    do {
      let outcome = response.failure?.code.rawValue ?? "internal"
      switch response.failure?.code.errorClass {
      case .internal?, nil:
        // A failure of the service itself is never left out.
        try activity.record(
          actor: try actor(of: request), operation: name, outcome: outcome, targets: [])
      default:
        // A client that is refused over and over must not be able to fill the log.
        try activity.recordRefusal(
          actor: try actor(of: request), operation: name, outcome: outcome)
      }
    } catch {
      reporter.report(error, operation: "record activity")
    }
  }

  /// A token that cannot even be decoded counts as unauthenticated, like an unknown one; a storage
  /// failure is thrown.
  func actor(of request: WireRequest) throws -> ActivityActor {
    do {
      return try activity.actor(for: try optionalToken(of: request))
    } catch IdentityError.unknownToken {
      return .unauthenticated
    }
  }

  private func perform(
    _ operation: Operation, request: WireRequest, arguments: Arguments,
    cancellation: WaitCancellation? = nil
  ) throws -> WireValue {
    switch operation {
    case .send, .inbox, .read, .acknowledge, .wait, .presenceReport:
      return try performAgent(
        operation, token: try token(of: request), arguments: arguments, cancellation: cancellation)
    case .ownerCredential:
      return try issueOwnerCredential(replacing: try optionalToken(of: request))
    case .events:
      throw RequestError.badRequest("events is not performed here")
    case .whoami:
      return WireMapping.caller(try caller.describe(token: try token(of: request)))
    case .startWaiting:
      return try performWaiting(token: try token(of: request), arguments: arguments)
    case .startReserve:
      return try performReserve(token: try token(of: request), arguments: arguments)
    case .startReport:
      return try performReport(token: try token(of: request), arguments: arguments)
    case .startList:
      return try performStartList(token: try token(of: request), arguments: arguments)
    case .activityList:
      return try performActivity(token: try token(of: request), arguments: arguments)
    case .health:
      return WireMapping.health(
        try health.report(
          ownerToken: try token(of: request), family: try arguments.optionalString("family")))
    case .healthCleanup:
      return try performCleanup(request: request, token: try token(of: request))
    default:
      return try performOwner(operation, token: try token(of: request), arguments: arguments)
    }
  }

  /// The token travels in the body of the request and nowhere else.
  func token(of request: WireRequest) throws -> CredentialToken {
    guard let token = try optionalToken(of: request) else { throw RequestError.tokenRequired }
    return token
  }

  private func optionalToken(of request: WireRequest) throws -> CredentialToken? {
    guard let text = request.token, !text.isEmpty else { return nil }
    guard let token = CredentialToken(encoded: text) else { throw IdentityError.unknownToken }
    return token
  }
}
