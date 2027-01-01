import CommunicationLineWire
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

  /// After a command that can disable an agent. That command is done whatever happens here.
  func forgetDisabledAgents(
    home: String?, tokenFile: String?, token: String? = nil, ofSocket socket: String? = nil
  ) {
    let machine = host.waking(home: home)
    // The consents of the installed store say nothing about the agents of another one.
    let own = (machine.storeFolder as NSString).appendingPathComponent(ServiceFiles.socketName)
    guard socket == nil || socket == own else { return }
    var wake = WakeSwitch(runner: self, host: machine, tokenFile: tokenFile)
    wake.givenToken = token
    wake.aside = true
    do {
      try wake.forgetDisabled()
    } catch {
      let reason = (error as? CommandFailure)?.message ?? "\(error)"
      standardError(
        "waking of a disabled agent is not switched off: \(reason); "
          + "run commline autostart disable --agent <id>")
    }
  }
}
