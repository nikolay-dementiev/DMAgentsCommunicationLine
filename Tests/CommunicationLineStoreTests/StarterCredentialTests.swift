import CommunicationLineApplication
import CommunicationLineDomain
import Foundation
import Testing

/// The starter credential belongs to the program that may start agents. Like the observer it is no
/// principal, and each of the two credentials of programs lives its own life.
struct StarterCredentialTests {
  @Test func test_anIssuedStarterToken_authenticatesAsTheStarter() throws {
    let fixture = try IdentityFixture()

    let token = try fixture.service.issueStarterCredential(ownerToken: fixture.owner)

    #expect(try fixture.service.authenticate(token) == .starter, "the token is the starter's")
  }

  @Test func test_issuingAgain_replacesTheStarterToken_andLeavesTheObservers() throws {
    let fixture = try IdentityFixture()
    let observer = try fixture.service.issueObserverCredential(ownerToken: fixture.owner)
    let first = try fixture.service.issueStarterCredential(ownerToken: fixture.owner)

    let second = try fixture.service.issueStarterCredential(ownerToken: fixture.owner)

    #expect(try fixture.service.authenticate(second) == .starter, "the new token works")
    #expect(throws: IdentityError.tokenRevoked, "the old one does not") {
      _ = try fixture.service.authenticate(first)
    }
    #expect(
      try fixture.service.authenticate(observer) == .observer, "the observer is another credential")
  }

  @Test func test_revoking_stopsTheStarterToken_andRevokingAgainChangesNothing() throws {
    let fixture = try IdentityFixture()
    let observer = try fixture.service.issueObserverCredential(ownerToken: fixture.owner)
    try fixture.service.revokeStarterCredential(ownerToken: fixture.owner)
    let token = try fixture.service.issueStarterCredential(ownerToken: fixture.owner)

    try fixture.service.revokeStarterCredential(ownerToken: fixture.owner)
    try fixture.service.revokeStarterCredential(ownerToken: fixture.owner)

    #expect(throws: IdentityError.tokenRevoked, "revoked") {
      _ = try fixture.service.authenticate(token)
    }
    #expect(try fixture.service.authenticate(observer) == .observer, "the observer's stays")
  }

  @Test func test_onlyTheOwner_issuesOrRevokes_andTheStarterReadsNothingOfTheOwners() throws {
    let fixture = try IdentityFixture()
    let observer = try fixture.service.issueObserverCredential(ownerToken: fixture.owner)
    let starter = try fixture.service.issueStarterCredential(ownerToken: fixture.owner)

    for caller in [observer, starter] {
      #expect(throws: IdentityError.ownerCredentialRequired, "issue") {
        _ = try fixture.service.issueStarterCredential(ownerToken: caller)
      }
      #expect(throws: IdentityError.ownerCredentialRequired, "revoke") {
        try fixture.service.revokeStarterCredential(ownerToken: caller)
      }
    }
    #expect(throws: IdentityError.ownerCredentialRequired, "not what the observer reads") {
      try fixture.service.authenticateOwnerOrObserver(starter)
    }
  }
}
