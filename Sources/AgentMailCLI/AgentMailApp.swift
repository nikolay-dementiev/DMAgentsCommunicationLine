import AgentMailAdapters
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

  // MARK: - Wiring

  struct Context {
    let invocation: Invocation
    let settings: AgentSettings
    let resolution: SettingsResolution
    let set: ChannelSet
    let ledger: JSONLLedger
    let events: JSONLEventLog
    let stateDir: String
    let commline: CommlineChannel?
    let complaints: Complaints
  }

  func execute(_ invocation: Invocation, complaints: Complaints) async throws -> RunResult {
    guard let home = environment["HOME"], !home.isEmpty else {
      return fail("home_unknown", "HOME is not set", status: .failed, json: invocation.json)
    }
    let settingsDir = invocation.settingsDir ?? "\(home)/.config/agent-mail"
    let bootstrap = invocation.stateDir ?? "\(home)/.local/state/agent-mail/\(invocation.agent)"
    let operation = Self.name(of: invocation.command)
    let bootstrapEvents = JSONLEventLog(
      path: "\(bootstrap)/events.jsonl", op: operation, complain: { complaints.add($0) })
    let limit = Duration.seconds(invocation.channelTimeoutSeconds)
    let runner = FoundationProcessRunner()
    let resolver = SettingsResolver(
      script: ScriptSettingsSource(directory: settingsDir, runner: runner, timeout: limit),
      cache: JSONFileChannelCache(path: "\(bootstrap)/channels.cache.json"), events: bootstrapEvents
    )
    let resolution = await resolver.resolve(agent: invocation.agent)
    guard let settings = resolution.settings else {
      let script = "\(settingsDir)/agents_settings_\(invocation.agent).sh"
      let reason = resolution.fallbackReason ?? "no settings"
      if case .status = invocation.command {
        return try await statusWithoutSettings(invocation, reason: reason, script: script)
      }
      return fail(
        "settings_unavailable", "no usable settings (\(reason)); expected \(script)",
        status: .failed,
        json: invocation.json)
    }

    let stateDir = settings.stateDir
    let events = JSONLEventLog(
      path: "\(stateDir)/events.jsonl", op: operation, complain: { complaints.add($0) })
    if stateDir != bootstrap {
      events.record(
        Event(kind: "settings_fallback", detail: "state_dir differs from the bootstrap folder"))
    }
    let stack = ChannelSetBuilder(runner: runner, timeout: limit, complain: { complaints.add($0) })
      .build(
        settings: settings, events: events,
        routeOverride: resolution.source == .script ? nil : .file)
    let context = Context(
      invocation: invocation, settings: settings, resolution: resolution, set: stack.set,
      ledger: stack.ledger,
      events: events, stateDir: stateDir, commline: stack.commline, complaints: complaints)
    return try await dispatch(context)
  }
}
