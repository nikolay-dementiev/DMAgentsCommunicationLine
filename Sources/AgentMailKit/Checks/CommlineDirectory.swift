import AgentMailCommlineChannel
import AgentMailApplication
import AgentMailDomain
import Foundation

/// One line of `commline principal list`.
public struct PrincipalInfo: Equatable, Sendable {
  public let id: String
  public let family: String
  public let role: String
  public let name: String
  public let enabled: Bool
  public let pending: Int
  public let listeningSinceMs: Int?
  /// How new mail reaches it, as the service says: `wakes`, `turn_end` or `none`.
  public let reach: String
  public let session: Session?

  /// The client session the principal last reported. The session id is not carried.
  public struct Session: Equatable, Sendable {
    public let client: String
    public let state: String
    public let turn: String
    public let reportedAtMs: Int

    public init(client: String, state: String, turn: String, reportedAtMs: Int) {
      self.client = client
      self.state = state
      self.turn = turn
      self.reportedAtMs = reportedAtMs
    }
  }

  public init(
    id: String, family: String, role: String, name: String, enabled: Bool, pending: Int,
    listeningSinceMs: Int?, reach: String = "none", session: Session? = nil
  ) {
    self.id = id
    self.family = family
    self.role = role
    self.name = name
    self.enabled = enabled
    self.pending = pending
    self.listeningSinceMs = listeningSinceMs
    self.reach = reach
    self.session = session
  }
}

/// What `commline autostart state` says: which agents the program that wakes will act on.
public struct StartStates: Equatable, Sendable {
  public struct Agent: Equatable, Sendable {
    public let state: String
    public let reason: String?

    public init(state: String, reason: String? = nil) {
      self.state = state
      self.reason = reason
    }
  }

  /// False when the program that wakes says nothing about now.
  public let known: Bool
  public let agents: [String: Agent]

  public init(known: Bool, agents: [String: Agent] = [:]) {
    self.known = known
    self.agents = agents
  }

  /// An agent that is not listed has nothing the program will act on.
  public func of(_ principalID: String) -> Agent {
    guard known else { return Agent(state: "unknown") }
    return agents[principalID] ?? Agent(state: "off")
  }
}

/// What the kit asks commline: the principals of one family, or of the whole store when `family`
/// is nil, with the read-only observer token.
/// It is the only commline command the kit runs besides the facade's own channel calls.
public protocol CommlineDirectory: Sendable {
  func principals(
    family: String?, channel: AgentSettings.CommlineChannel, observerTokenFile: String
  ) async throws -> [PrincipalInfo]
  func startStates(channel: AgentSettings.CommlineChannel) async throws -> StartStates
}

public struct ProcessCommlineDirectory: CommlineDirectory {
  private let runner: any ProcessRunner
  private let timeout: Duration

  public init(runner: any ProcessRunner, timeout: Duration) {
    self.runner = runner
    self.timeout = timeout
  }

  public func principals(
    family: String?, channel: AgentSettings.CommlineChannel, observerTokenFile: String
  ) async throws -> [PrincipalInfo] {
    let spec = ProcessSpec(
      executable: channel.binary,
      arguments: [
        "--store", channel.store, "--token-file", observerTokenFile, "--json", "principal", "list",
      ] + (family.map { ["--family", $0] } ?? []),
      environment: ["PATH": "/usr/bin:/bin", "LC_ALL": "C"],
      outputLimit: CommlineChannel.outputLimit)
    let result: ProcessResult
    do {
      result = try await runner.run(spec, timeout: timeout)
    } catch {
      throw KitFailure(code: "commline_failed", message: "cannot run commline: \(error)")
    }
    if result.timedOut {
      throw KitFailure(code: "commline_timeout", message: "commline did not answer in time")
    }
    switch result.status {
    case 0:
      guard !result.truncated else {
        throw KitFailure(
          code: "commline_failed",
          message: "the commline answer is cut: longer than \(CommlineChannel.outputLimit) bytes, "
            + "or left open")
      }
      return try parse(result.stdout)
    case 3:
      throw KitFailure(code: "commline_unreachable", message: "the commline service is not running")
    case 4, 5:
      throw KitFailure(
        code: "commline_refused",
        message: "commline refused the observer token (exit \(result.status))")
    case 6: return []
    default:
      let note = String(decoding: result.stderr.prefix(200), as: UTF8.self)
      throw KitFailure(
        code: "commline_failed", message: "principal list exited \(result.status): \(note)")
    }
  }

  public func startStates(channel: AgentSettings.CommlineChannel) async throws -> StartStates {
    let spec = ProcessSpec(
      executable: channel.binary,
      arguments: ["autostart", "state", "--store", channel.store, "--json"],
      environment: ["PATH": "/usr/bin:/bin", "LC_ALL": "C"],
      outputLimit: CommlineChannel.outputLimit)
    let result: ProcessResult
    do {
      result = try await runner.run(spec, timeout: timeout)
    } catch {
      throw KitFailure(code: "commline_failed", message: "cannot run commline: \(error)")
    }
    if result.timedOut {
      throw KitFailure(code: "commline_timeout", message: "commline did not answer in time")
    }
    guard result.status == 0, !result.truncated,
      let document = try? JSONSerialization.jsonObject(with: result.stdout) as? [String: Any],
      let known = document["known"] as? Bool, let listed = document["agents"] as? [[String: Any]]
    else {
      throw KitFailure(
        code: "commline_failed",
        message: "autostart state exited \(result.status) without its document")
    }
    var agents: [String: StartStates.Agent] = [:]
    for entry in listed {
      guard let id = entry["agent"] as? String, let state = entry["state"] as? String else {
        throw KitFailure(code: "commline_failed", message: "a start state entry is incomplete")
      }
      agents[id] = StartStates.Agent(state: state, reason: entry["reason"] as? String)
    }
    return StartStates(known: known, agents: agents)
  }

  private func session(_ value: Any?) -> PrincipalInfo.Session? {
    guard let object = value as? [String: Any], let client = object["client"] as? String,
      let state = object["state"] as? String, let turn = object["turn"] as? String,
      let reported = object["reported_at_ms"] as? Int
    else { return nil }
    return PrincipalInfo.Session(client: client, state: state, turn: turn, reportedAtMs: reported)
  }

  private func parse(_ data: Data) throws -> [PrincipalInfo] {
    guard let object = try? JSONSerialization.jsonObject(with: data),
      let list = object as? [[String: Any]]
    else {
      throw KitFailure(code: "commline_failed", message: "principal list is not a JSON array")
    }
    return try list.map { entry in
      guard let id = entry["id"] as? String, let family = entry["family"] as? String,
        let name = entry["name"] as? String, let enabled = entry["enabled"] as? Bool
      else { throw KitFailure(code: "commline_failed", message: "a principal entry is incomplete") }
      return PrincipalInfo(
        id: id, family: family, role: entry["role"] as? String ?? "", name: name,
        enabled: enabled, pending: entry["pending"] as? Int ?? 0,
        listeningSinceMs: entry["listening_since_ms"] as? Int,
        reach: entry["reach"] as? String ?? "none", session: session(entry["session"]))
    }
  }
}
