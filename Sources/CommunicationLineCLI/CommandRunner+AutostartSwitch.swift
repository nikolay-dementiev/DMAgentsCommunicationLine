import Foundation

/// `autostart enable` and `disable`: the only way waking is switched on, and the way back.
extension CommandRunner {
  func runWakeSwitch(_ invocation: Invocation) throws -> Int32 {
    let wake = WakeSwitch(
      runner: self, host: host.waking(home: invocation.single("home")),
      tokenFile: invocation.single("token-file"))
    if invocation.words.last == "enable" {
      try wake.enable(
        agent: try CommandCatalog.required(invocation, "agent"),
        families: invocation.all("from-family"), principals: invocation.all("from-principal"))
      return CommandExitStatus.success.rawValue
    }
    let all = invocation.flags.contains("all")
    let agent = invocation.single("agent")
    guard all != (agent != nil) else {
      throw UsageError("give --agent or --all, one of the two")
    }
    try wake.disable(agent: agent)
    return CommandExitStatus.success.rawValue
  }
}
