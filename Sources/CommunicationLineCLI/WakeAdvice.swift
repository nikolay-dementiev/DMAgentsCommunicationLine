/// What a person does about the state of an agent that can be woken.
enum WakeAdvice {
  static func todo(state: String, reason: String?) -> String {
    switch (state, reason) {
    case ("ready", _): return "nothing to do"
    case ("off", "stopped"), (_, "stopped"): return "run commline autostart resume"
    case ("off", _):
      return "nothing to wake for (mail sent before enable does not count); "
        + "a session open since before is woken after its next turn"
    case ("unknown", _):
      return "the program that wakes does not report; run commline setup doctor"
    default: return reason.map(held) ?? "see commline autostart log"
    }
  }

  private static func held(_ reason: String) -> String {
    switch reason {
    case "no_session", "no_turn_yet":
      return "open or resume a session of the agent; it is woken after its next turn"
    case "turn_open": return "wait until its turn ends"
    case "turn_failed", "interrupted": return "give the session one turn that ends normally"
    case "background_work":
      return "end the programs it left running in background, a dev server too"
    case "two_sessions": return "close all but one session of the agent"
    case "permission_checks_off": return "switch permission checks on in that session"
    case "no_inbox", "no_socket", "unsafe_socket", "other_process", "session_changed",
      "no_connection", "write_failed", "session_unclear", "not_posted":
      return "resume the session and let it finish one turn"
    case "not_handled", "no_activity", "late", "unresolved":
      return "open the session of the agent and look at its mail"
    case "limit": return "wait, or raise the limit with commline setting set"
    default: return "see commline autostart log"
    }
  }
}
