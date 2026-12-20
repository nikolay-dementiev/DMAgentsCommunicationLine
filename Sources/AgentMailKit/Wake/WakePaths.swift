import Foundation

/// Where `mail-wake` and the programs that talk about it keep their files. All of them are built
/// from the home folder: nothing is read from the environment or from a file.
public struct WakePaths: Sendable, Equatable {
  public let home: String

  public init(home: String) {
    self.home = home
  }

  public var settingsDir: String { "\(home)/.config/agent-mail" }
  public var wakeConfig: String { "\(settingsDir)/wake.json" }
  public var folder: String { "\(home)/Library/Application Support/agent-mail/wake" }
  public var state: String { "\(folder)/mail-wake-state.json" }
  public var heartbeat: String { "\(folder)/mail-wake-heartbeat.json" }
  public var log: String { "\(folder)/mail-wake.log" }
  public var lock: String { "\(folder)/mail-wake.lock" }
  public var program: String { "\(home)/Library/Application Support/agent-mail/bin/mail-wake" }
  public var launchAgent: String { "\(home)/Library/LaunchAgents/\(Self.label).plist" }

  public static let label = "com.commline.mail-wake"
}
