import CommunicationLineApplication
import CommunicationLineDomain

/// For the tests of documents where no client session has reported.
struct NoSessions: SessionReading {
  func current() throws -> [PrincipalID: Presence] { [:] }
}
