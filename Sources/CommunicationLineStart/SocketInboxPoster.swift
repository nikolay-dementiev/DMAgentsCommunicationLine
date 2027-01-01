import CommunicationLineApplication
import CommunicationLineDomain
import Darwin
import Foundation

/// Posts into the socket of a client session. The socket never answers, so all that is known is
/// what was written. The token of the socket is not used.
public struct SocketInboxPoster: InboxPosting {
  public typealias Write = @Sendable (Int32, UnsafeRawPointer, Int) -> Int

  public init(
    processes: any ProcessInspecting, userID: uid_t = geteuid(), patience: TimeInterval = 2,
    write: @escaping Write = { Darwin.write($0, $1, $2) }
  ) {}

  public func post(
    _ line: Data, to path: String, expecting process: ClientProcess
  ) -> PostOutcome {
    .notPosted(reason: "")
  }
}
