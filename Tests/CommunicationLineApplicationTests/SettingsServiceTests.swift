import CommunicationLineApplication
import CommunicationLineDomain
import Foundation
import Testing

@Suite struct SettingsServiceTests {
  private let instant = Date(timeIntervalSince1970: 1_700_000_000)
  private let limit = SettingAddress(key: "demo.limit", scope: .global, subject: nil)

  private func makeSUT() throws -> (
    service: SettingsService, store: SpySettingsStore, authenticator: StubAuthenticator
  ) {
    let store = SpySettingsStore()
    let authenticator = StubAuthenticator()
    let service = SettingsService(
      catalog: try SettingsCatalog.decode(from: demoCatalogJSON), store: store,
      clock: FixedClock(instant: instant), authenticator: authenticator)
    return (service, store, authenticator)
  }

  // MARK: - Reading

  @Test func test_effectiveValue_asAnAgent_usesTheFamilyAndIdOfTheAuthenticatedPrincipal() throws {
    let (service, store, authenticator) = try makeSUT()
    authenticator.result = .success(.principal(agentPrincipal))
    store.stored = StoredSettingValues(
      principal: .integer(1), family: .integer(2), global: .integer(3))

    let value = try service.effectiveValue(of: "demo.limit", token: sampleToken)

    #expect(value == .integer(1), "the principal value wins")
    #expect(store.lookups.count == 1, "the store is asked once")
    #expect(store.lookups.first?.family == "f", "the family comes from the authenticated principal")
    #expect(store.lookups.first?.principal == "p", "the id comes from the authenticated principal")
  }

  @Test func test_effectiveValue_asTheOwner_readsOnlyGlobalAndDefault() throws {
    let (service, store, _) = try makeSUT()

    #expect(
      try service.effectiveValue(of: "demo.limit", token: sampleToken) == .integer(5),
      "nothing stored: the default applies")
    #expect(store.lookups.first?.family == nil, "the owner has no family")
    #expect(store.lookups.first?.principal == nil, "the owner has no principal scope")
  }

  @Test func test_effectiveValue_rejectedToken_readsNothing() throws {
    let (service, store, authenticator) = try makeSUT()
    authenticator.result = .failure(.unknownToken)

    #expect(throws: IdentityError.unknownToken) {
      _ = try service.effectiveValue(of: "demo.limit", token: sampleToken)
    }
    #expect(store.lookups.isEmpty, "an unauthenticated caller reaches no stored value")
  }

  @Test func test_effectiveValue_unknownKey_isRejected() throws {
    let (service, _, _) = try makeSUT()

    #expect(throws: SettingsServiceError.unknownKey("demo.missing")) {
      _ = try service.effectiveValue(of: "demo.missing", token: sampleToken)
    }
  }

  @Test func test_effectiveValue_badTokenAndUnknownKey_doesNotRevealWhichKeysExist() throws {
    let (service, _, authenticator) = try makeSUT()
    authenticator.result = .failure(.unknownToken)

    #expect(throws: IdentityError.unknownToken) {
      _ = try service.effectiveValue(of: "demo.missing", token: sampleToken)
    }
  }

  // MARK: - Changing

  @Test func test_change_asTheOwner_isAppliedWithTheOwnerAsActorAndInjectedTime() throws {
    let (service, store, authenticator) = try makeSUT()
    let address = SettingAddress(key: "demo.limit", scope: .family, subject: "ops")

    let record = try service.change(address, to: .integer(7), ownerToken: sampleToken)

    #expect(authenticator.presented == [sampleToken.encoded], "the presented token is checked")
    #expect(store.applied.count == 1, "one change reaches the store")
    #expect(store.applied.first?.actor == SettingsService.ownerActor, "the owner is the actor")
    #expect(store.applied.first?.at == instant, "the time comes from the injected clock")
    #expect(record.newValue == .integer(7), "the audit record is returned")
  }

  @Test func test_change_withAnAgentToken_isRefusedAndNotApplied() throws {
    let (service, store, authenticator) = try makeSUT()
    authenticator.result = .success(.principal(agentPrincipal))

    #expect(throws: IdentityError.ownerCredentialRequired) {
      _ = try service.change(limit, to: .integer(7), ownerToken: sampleToken)
    }
    #expect(store.applied.isEmpty, "an agent cannot change settings")
  }

  @Test func test_change_rejectedToken_isRefusedAndNotApplied() throws {
    let (service, store, authenticator) = try makeSUT()
    authenticator.result = .failure(.tokenRevoked)

    #expect(throws: IdentityError.tokenRevoked) {
      _ = try service.change(limit, to: .integer(7), ownerToken: sampleToken)
    }
    #expect(store.applied.isEmpty, "nothing reaches the store")
  }

  @Test func test_change_valueOutsideTheRange_isRejectedAndNotApplied() throws {
    let (service, store, _) = try makeSUT()

    #expect(
      throws: SettingsServiceError.invalidValue(key: "demo.limit", reason: .aboveMaximum(10))
    ) {
      _ = try service.change(limit, to: .integer(11), ownerToken: sampleToken)
    }
    #expect(store.applied.isEmpty, "nothing reaches the store")
  }

  @Test func test_change_scopeTheKeyDoesNotAllow_isRejected() throws {
    let (service, store, _) = try makeSUT()
    let address = SettingAddress(key: "demo.budget", scope: .principal, subject: "p")

    #expect(throws: SettingsServiceError.scopeNotAllowed(key: "demo.budget", scope: .principal)) {
      _ = try service.change(address, to: .integer(5), ownerToken: sampleToken)
    }
    #expect(store.applied.isEmpty, "nothing reaches the store")
  }

  @Test func test_change_subjectDoesNotMatchTheScope_isRejected() throws {
    let (service, _, _) = try makeSUT()

    #expect(throws: SettingsServiceError.subjectRequired(.family)) {
      _ = try service.change(
        SettingAddress(key: "demo.limit", scope: .family, subject: ""), to: .integer(5),
        ownerToken: sampleToken)
    }
    #expect(throws: SettingsServiceError.subjectNotAllowed(.global)) {
      _ = try service.change(
        SettingAddress(key: "demo.limit", scope: .global, subject: "f"), to: .integer(5),
        ownerToken: sampleToken)
    }
  }

  @Test func test_change_unknownKey_isRejected() throws {
    let (service, _, _) = try makeSUT()

    #expect(throws: SettingsServiceError.unknownKey("demo.missing")) {
      _ = try service.change(
        SettingAddress(key: "demo.missing", scope: .global, subject: nil), to: .integer(5),
        ownerToken: sampleToken)
    }
  }

  // MARK: - Audit trail

  @Test func test_auditTrail_asTheOwner_isReadFromTheStore() throws {
    let (service, _, _) = try makeSUT()

    #expect(
      try service.auditTrail(of: "demo.limit", ownerToken: sampleToken).isEmpty,
      "the store's records are returned")
  }

  @Test func test_auditTrail_withAnAgentToken_isRefused() throws {
    let (service, _, authenticator) = try makeSUT()
    authenticator.result = .success(.principal(agentPrincipal))

    #expect(throws: IdentityError.ownerCredentialRequired) {
      _ = try service.auditTrail(of: "demo.limit", ownerToken: sampleToken)
    }
  }

  @Test func test_auditTrail_unknownKey_isRejected() throws {
    let (service, _, _) = try makeSUT()

    #expect(throws: SettingsServiceError.unknownKey("demo.missing")) {
      _ = try service.auditTrail(of: "demo.missing", ownerToken: sampleToken)
    }
  }
}

@Suite struct SettingsListingTests {
  private func makeSUT() throws -> (
    service: SettingsService, store: SpySettingsStore, authenticator: StubAuthenticator
  ) {
    let store = SpySettingsStore()
    let authenticator = StubAuthenticator()
    let service = SettingsService(
      catalog: try SettingsCatalog.decode(from: demoCatalogJSON), store: store,
      clock: FixedClock(instant: Date(timeIntervalSince1970: 1_700_000_000)),
      authenticator: authenticator)
    return (service, store, authenticator)
  }

  @Test func test_listing_asAPrincipal_resolvesEveryKeyFromItsOwnSubjectsOnly() throws {
    let (service, store, authenticator) = try makeSUT()
    authenticator.result = .success(.principal(agentPrincipal))
    store.stored = StoredSettingValues(principal: nil, family: .integer(2), global: .integer(3))
    store.rows = [
      StoredSettingRow(key: "demo.limit", scope: .family, subject: "other", value: .integer(9))
    ]

    let entries = try service.listing(token: sampleToken)

    #expect(entries.map(\.definition.key) == ["demo.budget", "demo.limit"], "sorted by key")
    #expect(entries[1].value == .integer(2), "the family value wins over global")
    #expect(entries[1].source == .family, "the source is named")
    #expect(entries.allSatisfy { $0.stored == nil }, "a principal gets no stored rows")
    #expect(store.rowReads == 0, "a principal's request never reads the rows of everyone")
    #expect(
      store.lookups.allSatisfy { $0.family == "f" && $0.principal == "p" },
      "every lookup is for the caller's own family and id")
  }

  @Test func test_listing_asTheOwner_carriesEveryStoredRow() throws {
    let (service, store, _) = try makeSUT()
    let row = StoredSettingRow(
      key: "demo.limit", scope: .family, subject: "ops", value: .integer(9))
    store.rows = [row]

    let entries = try service.listing(token: sampleToken)

    #expect(entries[1].stored == [row], "the owner sees the row of the key")
    #expect(entries[0].stored == [], "a key with no row has an empty list, not nil")
    #expect(entries[1].value == .integer(5), "the owner's value ignores family rows")
    #expect(entries[1].source == .default, "and says default")
  }

  @Test func test_listing_asAnObserver_isRefused() throws {
    let (service, store, authenticator) = try makeSUT()
    authenticator.result = .success(.observer)

    #expect(throws: IdentityError.ownerCredentialRequired) {
      _ = try service.listing(token: sampleToken)
    }
    #expect(store.lookups.isEmpty && store.rowReads == 0, "nothing is read for an observer")
  }

  @Test func test_listing_rejectedToken_readsNothing() throws {
    let (service, store, authenticator) = try makeSUT()
    authenticator.result = .failure(.unknownToken)

    #expect(throws: IdentityError.unknownToken) { _ = try service.listing(token: sampleToken) }
    #expect(store.lookups.isEmpty && store.rowReads == 0, "an unauthenticated caller reads nothing")
  }

  @Test func test_listing_valueEqualsEffectiveValue_forEveryKeyAndCaller() throws {
    let (service, store, authenticator) = try makeSUT()
    store.stored = StoredSettingValues(
      principal: .integer(1), family: .integer(2), global: .integer(3))
    for actor in [AuthenticatedActor.owner, .principal(agentPrincipal)] {
      authenticator.result = .success(actor)
      for entry in try service.listing(token: sampleToken) {
        #expect(
          entry.value == (try service.effectiveValue(of: entry.definition.key, token: sampleToken)),
          "list and get agree for \(entry.definition.key)")
      }
    }
  }
}

@Suite struct SettingsAuditPageTests {
  private static let catalog = Data(
    #"""
    {"settings":[
      {"key":"demo.limit","type":"integer","default":5,"range":{"min":1,"max":10},
       "scopes":["global","family","principal"],"description":"A demo limit."},
      {"key":"messaging.page_size","type":"integer","default":3,"range":{"min":1,"max":100},
       "scopes":["global"],"description":"The page size."}
    ]}
    """#.utf8)

  private func makeSUT() throws -> (
    service: SettingsService, store: SpySettingsStore, authenticator: StubAuthenticator
  ) {
    let store = SpySettingsStore()
    let authenticator = StubAuthenticator()
    let service = SettingsService(
      catalog: try SettingsCatalog.decode(from: Self.catalog), store: store,
      clock: FixedClock(instant: Date(timeIntervalSince1970: 1_700_000_000)),
      authenticator: authenticator)
    return (service, store, authenticator)
  }

  @Test func test_auditPage_asTheOwner_asksTheStoreForTheConfiguredPageSize() throws {
    let (service, store, _) = try makeSUT()
    let entry = SettingAuditEntry(
      id: 4,
      record: SettingAuditRecord(
        at: Date(timeIntervalSince1970: 1), actor: "owner",
        address: SettingAddress(key: "demo.limit", scope: .global, subject: nil), oldValue: nil,
        newValue: .integer(7)))
    store.auditResult = SettingAuditPage(entries: [entry], next: 4)

    let page = try service.auditPage(
      key: "demo.limit", after: 2, limit: nil, ownerToken: sampleToken)

    #expect(page == store.auditResult, "the page of the store is returned as it is")
    #expect(store.auditReads.count == 1, "one read")
    #expect(store.auditReads.first?.key == "demo.limit", "the key filter reaches the store")
    #expect(store.auditReads.first?.after == 2, "the cursor reaches the store")
    #expect(store.auditReads.first?.limit == 3, "no limit given: the page size setting applies")
  }

  @Test func test_auditPage_aSmallerLimit_isPassedOn_andAnyOtherIsRefused() throws {
    let (service, store, _) = try makeSUT()

    _ = try service.auditPage(key: nil, after: nil, limit: 2, ownerToken: sampleToken)

    #expect(store.auditReads.last?.limit == 2, "a smaller limit is honoured")
    for bad in [0, -1, 4] {
      #expect(throws: MessagingError.invalidPageLimit(bad)) {
        _ = try service.auditPage(key: nil, after: nil, limit: bad, ownerToken: sampleToken)
      }
    }
    #expect(store.auditReads.count == 1, "a refused limit reads nothing")
  }

  @Test func test_auditPage_unknownKey_isRefusedBeforeAnyRead() throws {
    let (service, store, _) = try makeSUT()

    #expect(throws: SettingsServiceError.unknownKey("no.such")) {
      _ = try service.auditPage(key: "no.such", after: nil, limit: nil, ownerToken: sampleToken)
    }
    #expect(store.auditReads.isEmpty, "nothing is read for an unknown key")
  }

  @Test func test_auditPage_anyoneButTheOwner_isRefused_andReadsNothing() throws {
    let (service, store, authenticator) = try makeSUT()

    for actor in [AuthenticatedActor.observer, .principal(agentPrincipal)] {
      authenticator.result = .success(actor)
      #expect(throws: IdentityError.ownerCredentialRequired) {
        _ = try service.auditPage(key: nil, after: nil, limit: nil, ownerToken: sampleToken)
      }
    }
    #expect(store.auditReads.isEmpty, "the trail is not read for them")
  }
}
