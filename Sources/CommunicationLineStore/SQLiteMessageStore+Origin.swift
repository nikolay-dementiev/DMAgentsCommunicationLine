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

  /// A letter that reaches an agent while its start is open brings into the start its roots,
  /// which the start is not charged for, and its depth, but only when a rule of the person lets its
  /// sender start this agent. `origin` is the start the letter was written in; a letter without one
  /// is its own root.
  func join(
    _ start: OpenStart, of recipient: PrincipalID, letter sequence: Int64, from sender: PrincipalID,
    writtenIn origin: OpenStart?, depth: Int64
  ) throws {
    // A rule of a family covers the agent itself, and an agent does not deepen its own start.
    guard sender != recipient else { return }
    let covering = try store.database.rows(
      """
      SELECT 1 FROM start_rules r CROSS JOIN principals s ON s.id = ?2
      WHERE r.agent = ?1 AND r.revoked_at_ms IS NULL AND r.after_seq < ?3
        AND ((r.source_kind = 'principal' AND r.source = s.id)
          OR (r.source_kind = 'family' AND r.source = s.family))
      LIMIT 1
      """, [.text(recipient.rawValue), .text(sender.rawValue), .integer(sequence)])
    guard !covering.isEmpty else { return }
    if let origin {
      try store.database.execute(
        """
        INSERT OR IGNORE INTO start_roots (start_id, root, charged, brought_by)
        SELECT ?1, root, 0, ?3 FROM start_roots WHERE start_id = ?2
        """,
        [.integer(start.id), .integer(origin.id), .integer(sequence)])
    } else {
      try store.database.execute(
        "INSERT OR IGNORE INTO start_roots (start_id, root, charged, brought_by) VALUES (?1, ?2, 0, ?2)",
        [.integer(start.id), .integer(sequence)])
    }
    try store.database.execute(
      "UPDATE starts SET depth = max(depth, ?2) WHERE id = ?1",
      [.integer(start.id), .integer(depth)])
  }
}
