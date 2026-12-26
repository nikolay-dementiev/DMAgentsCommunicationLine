/// How a start ended. Nothing ends one by time alone.
public enum StartOutcome: String, Sendable {
  /// The session finished the turn the start led to.
  case turnEnded = "turn_ended"
  case sessionEnded = "session_ended"
  /// The client the start waited for no longer runs.
  case processGone = "process_gone"
  /// The starter could not post what would have woken the session.
  case notPosted = "not_posted"
}

/// What the starter says it did with a reservation.
public enum StartResult: String, Sendable, CaseIterable {
  case posted
  case notPosted = "not_posted"
}
