import CommunicationLineApplication
import CommunicationLineDomain

/// What a send does to the open starts of the agents it names. All of it runs inside the
/// transaction of the send.
extension SQLiteMessageStore {
  struct OpenStart {
    let id: Int64
    let depth: Int64
  }

  /// The one read every send makes for the starts of the `count` agents it names.
  public static func openStartsSQL(agents count: Int) -> String {
    let places = (1...count).map { "?\($0)" }.joined(separator: ", ")
    return """
      SELECT agent, id, depth, client_pid, client_pid_start_ms FROM starts
      WHERE ended_at_ms IS NULL AND agent IN (\(places))
      """
  }

  /// The open starts of `agents`. One whose client no longer runs ends here and is not among them.
  func openStarts(of agents: [PrincipalID], at milliseconds: Int64) throws
    -> [PrincipalID: OpenStart]
  {
    let ids = Array(Set(agents))
    let rows = try store.database.rows(
      Self.openStartsSQL(agents: ids.count), ids.map { .text($0.rawValue) })
    var open: [PrincipalID: OpenStart] = [:]
    for row in rows {
      guard case .text(let agent) = row[0], case .integer(let id) = row[1],
        case .integer(let depth) = row[2], case .integer(let number) = row[3],
        let pid = Int32(exactly: number), case .integer(let started) = row[4]
      else { throw StoreError.invalidStoredIdentity("open start") }
      if try processes.isRunning(ClientProcess(id: pid, startMilliseconds: started)) {
        open[PrincipalID(agent)] = OpenStart(id: id, depth: depth)
      } else {
        try store.database.execute(
          "UPDATE starts SET ended_at_ms = ?1, outcome = 'process_gone' WHERE id = ?2",
          [.integer(milliseconds), .integer(id)])
      }
    }
    return open
  }

  /// Notes in `start` a letter that reached its agent while it was open: the start takes the roots
  /// of the letter, without being charged for them, and its greatest depth. `origin` is the start
  /// the letter was written in; a letter without one is its own root.
  func join(_ start: OpenStart, letter sequence: Int64, from origin: OpenStart?, depth: Int64)
    throws
  {
    try store.database.execute(
      "INSERT INTO start_letters (start_id, message_seq, role) VALUES (?1, ?2, 'joined')",
      [.integer(start.id), .integer(sequence)])
    if let origin {
      try store.database.execute(
        """
        INSERT OR IGNORE INTO start_roots (start_id, root, charged)
        SELECT ?1, root, 0 FROM start_roots WHERE start_id = ?2
        """,
        [.integer(start.id), .integer(origin.id)])
    } else {
      try store.database.execute(
        "INSERT OR IGNORE INTO start_roots (start_id, root, charged) VALUES (?1, ?2, 0)",
        [.integer(start.id), .integer(sequence)])
    }
    try store.database.execute(
      "UPDATE starts SET depth = max(depth, ?2) WHERE id = ?1",
      [.integer(start.id), .integer(depth)])
  }
}
