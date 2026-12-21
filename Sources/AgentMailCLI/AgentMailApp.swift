import AgentMailAdapters
import AgentMailCommlineChannel
import AgentMailShared
import AgentMailApplication
import AgentMailDomain
import Foundation

/// The composition root: the one place where concrete adapters are chosen and wired.
public struct AgentMailApp: Sendable {
  let environment: [String: String]
  let readStdin: @Sendable () -> Data

  public init(environment: [String: String], readStdin: @escaping @Sendable () -> Data) {
    self.environment = environment
    self.readStdin = readStdin
  }

  public func run(arguments: [String]) async -> RunResult {
    if let first = arguments.first, first == "--help" || first == "-h" {
      return RunResult(rendered: Rendered(stdout: Self.usage, stderr: ""), status: 0)
    }
    if arguments == ["--version"] {
      return RunResult(
        rendered: Rendered(stdout: AgentMailVersion.current + "\n", stderr: ""), status: 0)
    }
    let wantsJSON = arguments.contains("--json")
    let invocation: Invocation
    do {
      invocation = try ArgumentParser.parse(arguments, environment: environment)
    } catch let usage as UsageError {
      return fail("usage", usage.message, status: .usage, json: wantsJSON)
    } catch {
      return fail("internal", "\(error)", status: .failed, json: wantsJSON)
    }
    let complaints = Complaints()
    let result: RunResult
    do {
      result = try await execute(invocation, complaints: complaints)
    } catch is CancellationError {
      result = fail("interrupted", "interrupted", status: .failed, json: invocation.json)
    } catch let usage as UsageError {
      result = fail("usage", usage.message, status: .usage, json: invocation.json)
    } catch {
      result = fail("internal", "\(error)", status: .failed, json: invocation.json)
    }
    return appending(complaints, to: result, json: invocation.json)
  }

  /// Lines about files the run could not write reach the caller on every path. An error document
  /// stays the only thing on standard error under `--json`.
  private func appending(_ complaints: Complaints, to result: RunResult, json: Bool) -> RunResult {
    let text = complaints.text
    if text.isEmpty || (json && result.rendered.stderr.hasPrefix("{\"error\"")) { return result }
    return RunResult(
      rendered: Rendered(stdout: result.rendered.stdout, stderr: result.rendered.stderr + text),
      status: result.status)
  }

  /// What `agent-mail --help` prints: the global options and the operations.
  static let usage = """
    usage: agent-mail --as <name> [options] <operation> [arguments]

    options:
      --as <name>              the agent whose mail this is (required)
      --json                   print one JSON document instead of text
      --settings-dir <dir>     the folder of the settings master
      --state-dir <dir>        the folder of the agent's state
      --channel-timeout <s>    the limit for one channel call (default 5)
      --help, -h               print this text
      --version                print the release number

    operations:
      status                   which channels work and what is waiting
      inbox                    list unread mail
      read <key>               print one mail
      ack <key>                mark one mail handled
      resend <mail-id>         deliver a stored mail again
      send --to <peer> --tag <tag> --subject <text> --body-file <path|->
      wait [--running] [--poll-seconds <s>]
                               wait for mail, or report whether a waiter runs

    """

  // MARK: - Wiring

  struct Context {
    let invocation: Invocation
    let settings: AgentSettings
    let resolution: SettingsResolution
    let set: ChannelSet
    let ledger: JSONLLedger
    let events: any EventLog
    let stateDir: String
    let commline: CommlineChannel?
    let complaints: Complaints
    /// Set when the settings come from a cache that may no longer name the file mailbox.
    let fileSendRefusal: String?
    /// Set when the settings are the cached copy: a contact may have been removed since.
    let staleContactsRefusal: String?
  }

  func execute(_ invocation: Invocation, complaints: Complaints) async throws -> RunResult {
    guard let home = environment["HOME"], !home.isEmpty else {
      return fail("home_unknown", "HOME is not set", status: .failed, json: invocation.json)
    }
    let limit = Duration.seconds(invocation.channelTimeoutSeconds)
    let loader = AgentStackLoader(
      runner: FoundationProcessRunner(), complain: { complaints.add($0) })
    let loaded: AgentStackLoader.Loaded
    switch await loader.load(
      AgentStackLoader.Request(
        agent: invocation.agent, home: home, settingsDir: invocation.settingsDir,
        stateDir: invocation.stateDir, operation: Self.name(of: invocation.command),
        scriptTimeout: limit, channelTimeout: limit))
    {
    case .loaded(let value): loaded = value
    case .untrustedState(let refusal):
      return fail("state_dir_untrusted", refusal, status: .failed, json: invocation.json)
    case .noSettings(let reason, let script):
      if case .status = invocation.command {
        return try await statusWithoutSettings(invocation, reason: reason, script: script)
      }
      return fail(
        "settings_unavailable", "no usable settings (\(reason)); expected \(script)",
        status: .failed,
        json: invocation.json)
    }
    let context = Context(
      invocation: invocation, settings: loaded.settings, resolution: loaded.resolution,
      set: loaded.stack.set, ledger: loaded.stack.ledger,
      events: loaded.events, stateDir: loaded.settings.stateDir, commline: loaded.stack.commline,
      complaints: complaints,
      // Without a file mailbox nothing can reach a retired or switched one.
      fileSendRefusal: loaded.resolution.source == .script || loaded.settings.file == nil
        ? nil
        : CachedRouteCheck(
          master: "\(loaded.settingsDir)/agents_settings.json", cache: loaded.cachePath
        ).refusal(agent: invocation.agent),
      staleContactsRefusal: loaded.resolution.source == .script
        ? nil : "the contacts come from the cached copy of the settings")
    return try await dispatch(context)
  }
}
