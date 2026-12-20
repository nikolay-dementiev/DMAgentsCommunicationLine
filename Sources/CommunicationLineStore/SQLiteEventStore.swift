import CommunicationLineApplication
import CommunicationLineDomain
import Foundation

/// Reads the events of the SQLite database a page at a time.
public final class SQLiteEventStore: EventStore {
  private let store: SQLiteStore

  public init(store: SQLiteStore) {
    self.store = store
  }

  public func scan(after position: Int64, limit: Int) throws -> EventScan {
    EventScan(head: 0, events: [], through: 0)
  }

  public func bodies(ofMessages sequences: [Int64]) throws -> [Int64: String] { [:] }

  public func names(of principals: Set<PrincipalID>) throws -> [PrincipalID: PrincipalName] {
    [:]
  }
}
