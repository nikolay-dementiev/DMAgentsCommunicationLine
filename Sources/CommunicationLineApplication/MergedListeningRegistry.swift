import CommunicationLineDomain
import Foundation

/// Several registries that all say who is listening, read as one: a principal listens while any of
/// them says so, since the oldest of the times they give. The service uses it to count a parked
/// `wait` and a run that follows the event stream as the same thing for `health`.
public struct MergedListeningRegistry: ListeningRegistry {
  private let registries: [any ListeningRegistry]

  public init(_ registries: [any ListeningRegistry]) {
    self.registries = registries
  }

  public func listeningSince(_ principal: PrincipalID) -> Date? {
    registries.compactMap { $0.listeningSince(principal) }.min()
  }

  public func listeningPrincipals() -> Set<PrincipalID> {
    registries.reduce(into: Set<PrincipalID>()) { $0.formUnion($1.listeningPrincipals()) }
  }
}
