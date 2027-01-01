import CommunicationLineInstall
import CommunicationLineSetup
import Foundation

extension SystemHostCommands {
  public func waking(home: String?) -> any WakeHost {
    let layout = layout(for: home)
    return SystemWakeHost(
      layout: layout, job: StarterJob(home: layout.home, userID: user, launchd: control),
      mailWake: MailWakeJob(home: layout.home, userID: user, launchd: control),
      isInteractive: interactive, answer: askPerson)
  }
}

private struct SystemWakeHost: WakeHost {
  let layout: HostLayout
  let job: StarterJob
  let mailWake: MailWakeJob
  let isInteractive: Bool
  let answer: @Sendable (String) -> String?

  var storeFolder: String { layout.storeFolder.path }
  var mailWakeEnabled: Bool { mailWake.hasPlist }

  func ask(_ question: String) -> String? { answer(question) }

  func requireReady(
    agentID: String, name: String, identify: (String) throws -> String
  ) throws -> [String] {
    do {
      return try WakeReadiness(home: layout.home, files: DiskFileProbe(), store: storeFolder)
        .check(agentID: agentID, name: name, identify: identify)
    } catch let refusal as WakeReadiness.Refusal {
      throw WakeRefusal(why: refusal.why, wayOut: refusal.wayOut)
    }
  }

  func starterLoaded() throws -> Bool { try job.isLoaded() }
  func loadStarter() throws { try job.load() }
  func unloadStarter() throws { try job.unload() }
}
