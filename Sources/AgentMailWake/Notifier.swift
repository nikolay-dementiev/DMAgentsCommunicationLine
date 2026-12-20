import AgentMailApplication
import AgentMailWakeState
import Foundation

public enum NotifyOutcome: Equatable, Sendable {
  case shown
  /// A fixed word; what the notification said is never part of it.
  case failed(category: String)
}

/// Shows one notification to the person. Everything that decides whether to show is elsewhere.
public protocol Notifier: Sendable {
  func show(title: String, body: String) async -> NotifyOutcome
}

/// The notification centre through `osascript`. The script is a constant: the title and the body
/// reach it as arguments, so no text is ever read as code.
public struct OsascriptNotifier: Notifier {
  static let script = """
    function run(argv) {
      var app = Application.currentApplication();
      app.includeStandardAdditions = true;
      app.displayNotification(argv[1], { withTitle: argv[0] });
    }
    """

  private let runner: any ProcessRunner

  public init(runner: any ProcessRunner) {
    self.runner = runner
  }

  public func show(title: String, body: String) async -> NotifyOutcome {
    let spec = ProcessSpec(
      executable: "/usr/bin/osascript",
      arguments: ["-l", "JavaScript", "-e", Self.script, title, body], environment: [:],
      outputLimit: WakeLimits.childErrorBytes)
    do {
      let result = try await runner.run(spec, timeout: WakeLimits.notifierTimeout)
      if result.timedOut { return .failed(category: "notifier_timeout") }
      return result.status == 0 ? .shown : .failed(category: "notifier_failed")
    } catch {
      return .failed(category: "notifier_not_started")
    }
  }
}
