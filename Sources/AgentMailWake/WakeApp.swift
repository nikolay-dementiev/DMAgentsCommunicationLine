import AgentMailAdapters
import AgentMailDomain
import AgentMailHook
import AgentMailKit
import AgentMailNotifierExchange
import AgentMailWakeState
import Foundation

/// What the commands of `mail-wake` need from the machine.
public struct WakeAppDependencies: Sendable {
  public var paths: WakePaths
  public var now: @Sendable () -> Date
  public var notifier: any Notifier
  public var loadMaster: @Sendable () throws -> MasterFile
  /// What macOS was last seen to allow; nil when the notification program never ran.
  public var permission: @Sendable () throws -> NotificationPermission?
  /// Starts the loop of `run`; nil where a test does not run one.
  public var runLoop: (@Sendable () async -> Int32)?

  public init(
    paths: WakePaths, now: @escaping @Sendable () -> Date, notifier: any Notifier,
    loadMaster: @escaping @Sendable () throws -> MasterFile,
    permission: @escaping @Sendable () throws -> NotificationPermission? = { nil },
    runLoop: (@Sendable () async -> Int32)? = nil
  ) {
    self.paths = paths
    self.now = now
    self.notifier = notifier
    self.loadMaster = loadMaster
    self.permission = permission
    self.runLoop = runLoop
  }
}

/// The command line of `mail-wake`.
public struct WakeApp: Sendable {
  enum Exit: Int32 { case done = 0, failed = 1, usage = 2, refused = 3 }

  let dependencies: WakeAppDependencies

  public init(_ dependencies: WakeAppDependencies) {
    self.dependencies = dependencies
  }

  public func run(_ arguments: [String]) async -> KitResult {
    if arguments == ["--help"] {
      return KitResult(stdout: WakeArguments.usage, stderr: "", status: 0)
    }
    if arguments == ["--version"] {
      return KitResult(stdout: AgentMailVersion.current + "\n", stderr: "", status: 0)
    }
    let command: WakeCommand
    do {
      command = try WakeArguments.parse(arguments)
    } catch let usage as WakeUsage {
      return Self.say(usage.message + "\n" + WakeArguments.usage, .usage)
    } catch {
      return Self.say("\(error)\n", .failed)
    }
    switch command {
    case .run:
      guard let loop = dependencies.runLoop else {
        return Self.say("run is not available here\n", .failed)
      }
      return KitResult(stdout: "", stderr: "", status: await loop())
    case .notifyTest: return await notifyTest()
    case .status(let json): return status(json: json)
    case .pause(let target, let length): return pause(target, length)
    case .resume(let target): return resume(target)
    case .detail(let detail): return setDetail(detail)
    }
  }

  static func say(_ text: String, _ exit: Exit) -> KitResult {
    exit == .done
      ? KitResult(stdout: text, stderr: "", status: 0)
      : KitResult(stdout: "", stderr: text, status: exit.rawValue)
  }

  private static func remedy(_ category: String) -> String {
    switch category {
    case "permission_not_asked": return "In a terminal, run: commline mail-wake enable"
    case "permission_denied", "style_none", "quiet_only":
      return "Change it in System Settings, Notifications, commline."
    case "not_installed": return "Run: commline install"
    case "exchange_untrusted", "exchange_failed":
      return "Look at the folder agent-mail/notifier in Library/Application Support: it and its "
        + "exchange folder must be yours alone (mode 0700)."
    default: return "Try again; status says what macOS allows."
    }
  }

  private func notifyTest() async -> KitResult {
    let outcome = await dependencies.notifier.show(
      WakeNotice(
        title: "mail-wake test", countsTitle: "mail-wake test",
        body: "If you can read this, notifications reach you.", keys: [], id: "system"))
    switch outcome {
    case .shown:
      return Self.say(
        "A test notification was sent. If you did not see it, check System Settings, "
          + "Notifications, commline.\n", .done)
    case .failed(let category):
      return Self.say(
        "The notification could not be shown (\(category)). \(Self.remedy(category))\n", .failed)
    }
  }
}
