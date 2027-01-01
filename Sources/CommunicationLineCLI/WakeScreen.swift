import Foundation

/// What a person reads before waking is switched on.
struct WakeScreen {
  struct Limits {
    let warmAgent: Int64
    let warmAll: Int64
    let coldAgent: Int64
    let coldAll: Int64
    let weekBudget: Int64
    let warmPrice: Int64
    let coldPrice: Int64
  }

  let agent: String
  let sources: [String]
  let limits: Limits
  let mailWakeEnabled: Bool

  var lines: [String] {
    let warm = limits.weekBudget / max(limits.warmPrice, 1)
    let cold = limits.weekBudget / max(limits.coldPrice, 1)
    return [
      "Waking for \(agent)",
      "",
      "What happens: one fixed line is put into a session of this agent that is open and silent.",
      "A closed session is never opened.",
      "Who can cause it: \(sources.joined(separator: ", ")).",
      "This session works with the permissions you gave it, and nobody watches.",
      "",
      "How often at most, in 5 hours:",
      "  this agent: \(limits.warmAgent) warm, \(limits.coldAgent) cold",
      "  all agents: \(limits.warmAll) warm, \(limits.coldAll) cold",
      "A week holds \(warm) warm or \(cold) cold wakes; after that waking pauses.",
      "",
      "Cost: each wake takes from the limit of your plan, or is billed when usage credits are on.",
      "These numbers are our estimate, not a ceiling for a bill. A letter that asks for real work",
      "costs more.",
      "The way a session is woken is not documented by its vendor and can end with an update.",
      "Then the mail waits, and commline autostart status says why.",
      mailWakeEnabled
        ? "mail-wake runs: it tells you when waking is held."
        : "Nothing tells you when waking is held: mail-wake is off. Turn it on with "
          + "\"commline mail-wake enable\".",
      "",
      "Switch it off: commline autostart disable --agent \(agent)",
      "Stop everything at once: commline autostart stop",
      "",
    ]
  }
}
