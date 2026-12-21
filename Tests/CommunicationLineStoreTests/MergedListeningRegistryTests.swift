import CommunicationLineApplication
import CommunicationLineDomain
import Foundation
import Testing

/// A parked wait and a following run read as one listening state.
@Suite struct MergedListeningRegistryTests {
  private struct Fixed: ListeningRegistry {
    let since: [PrincipalID: Date]
    func listeningSince(_ principal: PrincipalID) -> Date? { since[principal] }
    func listeningPrincipals() -> Set<PrincipalID> { Set(since.keys) }
  }

  private let alice = PrincipalID("alice")
  private let bob = PrincipalID("bob")
  private let early = Date(timeIntervalSince1970: 1_800_000_000)
  private let late = Date(timeIntervalSince1970: 1_800_000_100)

  @Test func test_listeningSince_isTheOldestOfTheRegistries() {
    let merged = MergedListeningRegistry([
      Fixed(since: [alice: late]), Fixed(since: [alice: early, bob: late]),
    ])

    #expect(merged.listeningSince(alice) == early, "the oldest time wins")
    #expect(merged.listeningSince(bob) == late, "a principal known to one registry is listening")
    #expect(merged.listeningSince(PrincipalID("carol")) == nil, "nobody else is")
  }

  @Test func test_listeningPrincipals_isTheUnion() {
    let merged = MergedListeningRegistry([Fixed(since: [alice: early]), Fixed(since: [bob: late])])

    #expect(merged.listeningPrincipals() == [alice, bob], "every principal any registry lists")
    #expect(MergedListeningRegistry([]).listeningPrincipals().isEmpty, "no registry, no listener")
  }
}
