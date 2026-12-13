import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStore
import Foundation
import Testing

private struct FixedListening: ListeningRegistry {
  let principals: Set<PrincipalID>
  static let since = Date(timeIntervalSince1970: 1_800_000_123)

  func listeningSince(_ principal: PrincipalID) -> Date? {
    principals.contains(principal) ? Self.since : nil
  }

  func listeningPrincipals() -> Set<PrincipalID> { principals }

  func watchedSince(_ principal: PrincipalID) -> Date? { nil }
}

/// What a token learns about itself, on a real store.
struct CallerServiceTests {
  private func caller(_ world: MessagingFixture, listening: Set<PrincipalID> = [])
    -> CallerService
  {
    CallerService(
      identity: world.identity.service, rights: world.rights,
      directory: SQLiteDirectoryStore(store: world.identity.store),
      listening: FixedListening(principals: listening))
  }

  @Test func test_theOwner_isDescribedWithoutAPrincipal() throws {
    let world = try MessagingFixture()

    let described = try caller(world).describe(token: world.owner)

    #expect(described.kind == .owner, "the owner")
    #expect(described.principal == nil, "the owner is not a principal")
    #expect(described.pending == nil, "no mailbox")
    #expect(described.listeningSince == nil, "no wait")
    #expect(described.rights == nil, "no send or read rights of a principal")
  }

  @Test func test_theObserver_isDescribedWithoutAPrincipal() throws {
    let world = try MessagingFixture()
    let observer = try world.identity.service.issueObserverCredential(ownerToken: world.owner)

    let described = try caller(world).describe(token: observer)

    #expect(described.kind == .observer, "the observer")
    #expect(described.principal == nil, "the observer is not a principal")
    #expect(described.pending == nil, "no mailbox")
    #expect(described.rights == nil, "no rights of a principal")
  }

  @Test func test_aPrincipal_isDescribedWithItsOwnData() throws {
    let world = try MessagingFixture()

    let described = try caller(world).describe(token: world.alphaHeadToken)

    #expect(described.kind == .principal, "a principal")
    #expect(described.principal == world.alphaHead, "its own identity")
    #expect(described.pending == 0, "nothing waits for it")
    #expect(described.listeningSince == nil, "it is not listening")
  }

  @Test func test_pending_isTheCountOfTheInboxAndOfTheDirectory() throws {
    let world = try MessagingFixture()
    try world.mail(from: world.alphaPeerToken, to: world.alpha, "one")
    try world.mail(from: world.alphaPeerToken, to: world.alpha, "two")
    try world.mail(from: world.alphaToken, to: world.alphaPeer, "other")

    let described = try caller(world).describe(token: world.alphaToken)
    let inbox = try world.messages.inbox(token: world.alphaToken, after: nil)
    let listed = try SQLiteDirectoryStore(store: world.identity.store).principals(family: "A")
      .first { $0.principal.id == world.alpha.id }

    #expect(described.pending == 2, "two deliveries wait")
    #expect(described.pending == inbox.entries.count, "the same as the inbox shows")
    #expect(described.pending == listed?.pending, "the same as the principal list counts")
  }

  @Test func test_listening_isTheStartOfTheParkedWait() throws {
    let world = try MessagingFixture()

    let listening = try caller(world, listening: [world.alpha.id]).describe(
      token: world.alphaToken)
    let silent = try caller(world, listening: [world.alpha.id]).describe(token: world.betaToken)

    #expect(listening.listeningSince == FixedListening.since, "a wait is parked")
    #expect(silent.listeningSince == nil, "another principal's wait is not its own")
  }

  @Test func test_aPrincipalWithoutRules_canSendOnlyToItsOwnFamily() throws {
    let world = try MessagingFixture()

    let rights = try #require(try caller(world).describe(token: world.alphaToken).rights)

    #expect(rights.family == "A", "its family")
    #expect(rights.canSendToFamilies == ["A"], "only its own family")
    #expect(rights.readGrants.isEmpty, "no grants")
  }

  @Test func test_aSendRule_addsTheFamilyItAllows_andOnlyForTheSender() throws {
    let world = try MessagingFixture()
    try world.rights.allowSending(from: "A", to: "B", ownerToken: world.owner)
    try world.rights.allowSending(from: "B", to: "C", ownerToken: world.owner)

    let alpha = try #require(try caller(world).describe(token: world.alphaToken).rights)
    let beta = try #require(try caller(world).describe(token: world.betaToken).rights)

    #expect(alpha.canSendToFamilies == ["A", "B"], "A may send to B")
    #expect(beta.canSendToFamilies == ["B", "C"], "B has its own rule, not A's")
  }

  @Test func test_readGrants_areThoseThatNameTheCallerOrItsFamily_andAreLive() throws {
    let world = try MessagingFixture()
    let owner = world.owner
    let future = Date(timeIntervalSince1970: 1_900_000_000)
    let soon = Date(timeIntervalSince1970: 1_800_000_500)
    _ = try world.rights.addReadGrant(
      reader: .family("A"), target: .family("B"), expiresAt: nil, ownerToken: owner)
    _ = try world.rights.addReadGrant(
      reader: .principal(world.alpha.id), target: .global, expiresAt: future, ownerToken: owner)
    let revoked = try world.rights.addReadGrant(
      reader: .family("A"), target: .principal(world.beta.id), expiresAt: nil, ownerToken: owner)
    try world.rights.revokeReadGrant(id: revoked, ownerToken: owner)
    _ = try world.rights.addReadGrant(
      reader: .family("A"), target: .family("C"), expiresAt: soon, ownerToken: owner)
    _ = try world.rights.addReadGrant(
      reader: .family("B"), target: .global, expiresAt: nil, ownerToken: owner)

    world.clock.instant = Date(timeIntervalSince1970: 1_800_001_000)

    let rights = try #require(try caller(world).describe(token: world.alphaToken).rights)

    #expect(rights.readGrants.count == 2, "the live ones that name it or its family")
    #expect(
      rights.readGrants.map(\.target).sorted { "\($0)" < "\($1)" } == [.family("B"), .global],
      "the targets, not the grants of another family")
    #expect(
      rights.readGrants.allSatisfy {
        !$0.isRevoked && ($0.expiresAt ?? future) > world.clock.now()
      },
      "none revoked or expired")
  }

  @Test func test_rights_areWhatTheSendAndReadDecisionsUse() throws {
    let world = try MessagingFixture()

    let direct = try world.rights.effectiveRights(token: world.alphaToken)
    let described = try caller(world).describe(token: world.alphaToken).rights

    #expect(described == direct, "one function decides, so the two cannot disagree")
  }

  @Test func test_anUnknownRevokedOrDisabledToken_isRefusedAsElsewhere() throws {
    let world = try MessagingFixture()
    let service = world.identity.service
    try service.disablePrincipal(world.alphaPeer.id, ownerToken: world.owner)
    let replaced = world.owner
    _ = try service.issueOwnerCredential(replacing: replaced)

    #expect(throws: IdentityError.unknownToken) {
      _ = try caller(world).describe(
        token: CredentialToken(encoded: String(repeating: "a", count: 43))!)
    }
    #expect(throws: IdentityError.tokenRevoked) { _ = try caller(world).describe(token: replaced) }
    #expect(throws: IdentityError.principalDisabled) {
      _ = try caller(world).describe(token: world.alphaPeerToken)
    }
  }

  @Test func test_summaryOf_isTheEntryOfTheListing_andNilForAnUnknownPrincipal() throws {
    let world = try MessagingFixture()
    try world.rights.allowSending(from: "A", to: "B", ownerToken: world.owner)
    try world.mail(from: world.alphaToken, to: world.beta, "x")
    let directory = SQLiteDirectoryStore(store: world.identity.store)

    for principal in [world.alpha, world.alphaPeer, world.alphaHead, world.beta] {
      let listed = try directory.principals(family: nil).first { $0.principal.id == principal.id }
      #expect(try directory.summary(of: principal.id) == listed, "\(principal.displayName)")
    }
    #expect(try directory.summary(of: PrincipalID("nobody")) == nil, "no such principal")
  }
}
