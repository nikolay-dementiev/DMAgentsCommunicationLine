import AgentMailDomain
import Testing

@Suite struct PeerResolutionTests {
  private func peer(_ name: String, _ family: String?) -> Peer {
    Peer(
      name: name, role: nil, principalID: "pid-\(family ?? "none")-\(name)", mode: .commline,
      family: family)
  }

  @Test func aBareNameThatOnePeerHasIsFound() {
    let peers = [peer("bob", "fam"), peer("ann", "other")]
    #expect(Peer.resolve("ann", among: peers) == .found(peers[1]), "unique across families")
  }

  @Test func aBareNameOfTwoFamiliesIsAmbiguousAndListsTheQualifiedNames() {
    let peers = [peer("ann", "other"), peer("ann", "fam"), peer("bob", "fam")]
    #expect(
      Peer.resolve("ann", among: peers) == .ambiguous(["fam/ann", "other/ann"]),
      "both ways to write it, sorted")
  }

  @Test func aQualifiedNameFindsExactlyThatPeer() {
    let peers = [peer("ann", "other"), peer("ann", "fam")]
    #expect(Peer.resolve("other/ann", among: peers) == .found(peers[0]), "the family decides")
    #expect(Peer.resolve("fam/ann", among: peers) == .found(peers[1]), "and the other one")
  }

  @Test func theFamilyIsEverythingBeforeTheLastSlash() {
    let peers = [peer("x", "a/b")]
    #expect(Peer.resolve("a/b/x", among: peers) == .found(peers[0]), "an agent name has no slash")
  }

  @Test func anUnknownNameOrFamilyIsUnknown() {
    let peers = [peer("ann", "other")]
    #expect(Peer.resolve("zed", among: peers) == .unknown, "no such name")
    #expect(Peer.resolve("fam/ann", among: peers) == .unknown, "no such family")
    #expect(Peer.resolve("other/zed", among: peers) == .unknown, "no such name in the family")
    #expect(Peer.resolve("", among: peers) == .unknown, "an empty name")
  }

  @Test func aPeerWithoutAFamilyAnswersToItsBareNameOnly() {
    let peers = [peer("bob", nil)]
    #expect(
      Peer.resolve("bob", among: peers) == .found(peers[0]), "the bare name of an old document")
    #expect(Peer.resolve("fam/bob", among: peers) == .unknown, "a family it never printed")
  }
}
