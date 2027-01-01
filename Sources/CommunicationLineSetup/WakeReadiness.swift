import CommunicationLineInstall
import Foundation

/// Whether an agent can be woken: what is looked at before a person is asked to switch it on.
public struct WakeReadiness {
  public struct Refusal: Error, Equatable {
    public let code: String
    public let why: String
    public let wayOut: String
  }

  public init(
    home: URL, files: any FileProbe, store: String, managedSettings: [String]? = nil
  ) {}

  /// The folders the agent is bound to, each with a hook that reports every event.
  /// - Parameter identify: the principal id a token file stands for.
  public func check(
    agentID: String, name: String, identify: (String) throws -> String
  ) throws -> [String] {
    []
  }
}
