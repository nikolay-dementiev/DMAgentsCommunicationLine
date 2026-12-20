/// How the name a sender typed after `--to` finds its peer.
public enum PeerChoice: Equatable, Sendable {
  case found(Peer)
  case unknown
  /// Two or more peers have the bare name; the list holds the `family/name` forms that tell them apart.
  case ambiguous([String])
}

extension Peer {
  /// `family/name` for a peer that has a family, the bare name for one that has none.
  public var qualifiedName: String { family.map { "\($0)/\(name)" } ?? name }

  /// A bare name finds the one peer that has it. A `family/name` finds exactly that peer: an agent
  /// name never holds a slash, so the family is everything before the last one.
  public static func resolve(_ text: String, among peers: [Peer]) -> PeerChoice {
    if let slash = text.lastIndex(of: "/") {
      let family = String(text[..<slash])
      let name = String(text[text.index(after: slash)...])
      guard let match = peers.first(where: { $0.family == family && $0.name == name }) else {
        return .unknown
      }
      return .found(match)
    }
    let named = peers.filter { $0.name == text }
    switch named.count {
    case 0: return .unknown
    case 1: return .found(named[0])
    default: return .ambiguous(named.map(\.qualifiedName).sorted())
    }
  }
}
