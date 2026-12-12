import AgentMailDomain
import Foundation

/// Runs the agent's settings view script and returns its raw output.
public protocol SettingsScript: Sendable {
  func run(agent: String) async throws -> Data
}

/// The last good settings document (no tokens: only token file paths).
public protocol ChannelCache: Sendable {
  func loadLastGood() throws -> Data?
  func store(_ document: Data) throws
  /// The script still prints the stored document: the cache is as current as this moment.
  func confirmUnchanged() throws
}

public struct SettingsResolution: Sendable, Equatable {
  public enum Source: String, Sendable { case script, cache, none }

  public let settings: AgentSettings?
  /// The mode used for routing: `file` whenever the script could not be trusted.
  public let effectiveMode: Mode
  public let source: Source
  public let fallbackReason: String?
}

/// Reads settings only through the view script and fails safe to `file` plus the cached channels.
public struct SettingsResolver: Sendable {
  private let script: any SettingsScript
  private let cache: any ChannelCache
  private let events: any EventLog

  public init(script: any SettingsScript, cache: any ChannelCache, events: any EventLog) {
    self.script = script
    self.cache = cache
    self.events = events
  }

  public func resolve(agent: String) async -> SettingsResolution {
    let cached = loadCached(of: agent)
    let output: Data
    do {
      output = try await script.run(agent: agent)
    } catch {
      return fallback(reason: "settings script failed: \(error)", cached: cached)
    }
    let settings: AgentSettings
    do {
      settings = try AgentSettings.parse(output)
    } catch {
      return fallback(reason: "settings document rejected: \(error)", cached: cached)
    }
    guard settings.agent == agent else {
      return fallback(
        reason: "settings document rejected: it is for agent \(settings.agent), not \(agent)",
        cached: cached)
    }
    if cached.data != output { storeInCache(output) } else { confirmCache() }
    return SettingsResolution(
      settings: settings, effectiveMode: settings.mode, source: .script, fallbackReason: nil)
  }

  private func loadCached(of agent: String) -> (data: Data?, settings: AgentSettings?) {
    do {
      guard let data = try cache.loadLastGood() else { return (nil, nil) }
      do {
        let settings = try AgentSettings.parse(data)
        guard settings.agent == agent else {
          events.record(
            Event(
              kind: "settings_fallback",
              detail: "channel cache rejected: it is for agent \(settings.agent)"))
          return (data, nil)
        }
        return (data, settings)
      } catch {
        events.record(Event(kind: "settings_fallback", detail: "channel cache rejected: \(error)"))
        return (data, nil)
      }
    } catch {
      events.record(Event(kind: "settings_fallback", detail: "channel cache unreadable: \(error)"))
      return (nil, nil)
    }
  }

  private func storeInCache(_ document: Data) {
    do {
      try cache.store(document)
    } catch {
      events.record(Event(kind: "settings_fallback", detail: "channel cache not written: \(error)"))
    }
  }

  private func confirmCache() {
    do {
      try cache.confirmUnchanged()
    } catch {
      events.record(
        Event(kind: "settings_fallback", detail: "channel cache not confirmed: \(error)"))
    }
  }

  private func fallback(
    reason: String, cached: (data: Data?, settings: AgentSettings?)
  ) -> SettingsResolution {
    events.record(Event(kind: "settings_fallback", detail: reason))
    return SettingsResolution(
      settings: cached.settings, effectiveMode: .file,
      source: cached.settings == nil ? .none : .cache, fallbackReason: reason)
  }
}
