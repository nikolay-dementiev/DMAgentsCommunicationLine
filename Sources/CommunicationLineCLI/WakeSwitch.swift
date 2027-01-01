import CommunicationLineDomain
import CommunicationLineStart
import Foundation

/// Switching waking on and off, with the token of the owner.
struct WakeSwitch {
  static let patience: TimeInterval = 10

  struct Agent {
    let id: PrincipalID
    let family: String
    let name: String
    var label: String { "\(family)/\(name)" }
  }

  struct Rule {
    let id: Int64
    /// `family:<name>` or `principal:<id>`, as the consent keeps it.
    let source: String
  }

  let runner: CommandRunner
  let host: any WakeHost
  let tokenFile: String?
  /// The token a command already read, so that standard input is not read twice.
  var givenToken: String?
  /// Set when the command that runs has an answer of its own on standard output.
  var aside = false

  func say(_ line: String) {
    aside ? runner.standardError(line) : runner.standardOutput(line)
  }

  var store: URL { URL(fileURLWithPath: host.storeFolder, isDirectory: true) }
  var consents: ConsentStore { ConsentStore(storeFolder: store) }
  var starterToken: StarterTokenFile { StarterTokenFile(storeFolder: store) }
}
