import Foundation

/// The part of `wake.json` that `mail-wake` owns: who is not to be notified, and how much a
/// notification says. Pure data; reading and writing the file is elsewhere.
public struct NotificationSettings: Equatable, Sendable {
  public struct Fault: Error, CustomStringConvertible {
    public let description: String
  }

  public enum Until: Equatable, Sendable {
    case forever
    case until(Date)

    public func covers(_ now: Date) -> Bool {
      switch self {
      case .forever: return true
      case .until(let end): return now < end
      }
    }
  }

  public var pausedAll: Until?
  /// Families by name.
  public var pausedFamilies: [String: Until] = [:]
  /// Agents by the principal id, or `family/name` for an agent without one. Never a bare name:
  /// two families may share it.
  public var pausedAgents: [String: Until] = [:]
  public var detail: NotificationDetail = .names

  public init() {}

  public func isPaused(key: String, family: String, now: Date) -> Bool {
    if pausedAll?.covers(now) == true { return true }
    if pausedFamilies[family]?.covers(now) == true { return true }
    return pausedAgents[key]?.covers(now) == true
  }

  /// Without the pauses that have ended.
  public func pruned(now: Date) -> NotificationSettings {
    var copy = self
    if let all = copy.pausedAll, !all.covers(now) { copy.pausedAll = nil }
    copy.pausedFamilies = copy.pausedFamilies.filter { $0.value.covers(now) }
    copy.pausedAgents = copy.pausedAgents.filter { $0.value.covers(now) }
    return copy
  }

  // MARK: - JSON

  public static func parse(_ value: Any?) throws -> NotificationSettings {
    var settings = NotificationSettings()
    guard let value else { return settings }
    guard let object = value as? [String: Any] else { throw Fault(description: "not an object") }
    let known: Set<String> = ["paused", "detail"]
    if let stray = object.keys.first(where: { !known.contains($0) }) {
      throw Fault(description: "unknown key \(stray.debugDescription)")
    }
    if let raw = object["detail"] {
      guard let text = raw as? String, let detail = NotificationDetail(rawValue: text) else {
        throw Fault(description: "detail is not names or minimal")
      }
      settings.detail = detail
    }
    guard let paused = object["paused"] else { return settings }
    guard let table = paused as? [String: Any] else {
      throw Fault(description: "paused is not an object")
    }
    if let stray = table.keys.first(where: { !["all", "families", "agents"].contains($0) }) {
      throw Fault(description: "unknown key in paused: \(stray.debugDescription)")
    }
    if let all = table["all"], !(all is NSNull) { settings.pausedAll = try until(all) }
    settings.pausedFamilies = try entries(table["families"], "families")
    settings.pausedAgents = try entries(table["agents"], "agents")
    guard settings.pausedFamilies.count + settings.pausedAgents.count <= WakeLimits.pauseEntries
    else { throw Fault(description: "more than \(WakeLimits.pauseEntries) pauses") }
    return settings
  }

  public func jsonObject() -> [String: Any] {
    var paused: [String: Any] = [:]
    if let pausedAll { paused["all"] = Self.json(pausedAll) }
    if !pausedFamilies.isEmpty { paused["families"] = pausedFamilies.mapValues(Self.json) }
    if !pausedAgents.isEmpty { paused["agents"] = pausedAgents.mapValues(Self.json) }
    var object: [String: Any] = ["detail": detail.rawValue]
    if !paused.isEmpty { object["paused"] = paused }
    return object
  }

  private static func json(_ until: Until) -> Any {
    switch until {
    case .forever: return "forever"
    case .until(let date): return Int((date.timeIntervalSince1970 * 1000).rounded())
    }
  }

  private static func until(_ value: Any) throws -> Until {
    if let text = value as? String {
      guard text == "forever" else { throw Fault(description: "a pause ends at a time or forever") }
      return .forever
    }
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
      let milliseconds = Int(exactly: number.doubleValue), milliseconds >= 0
    else { throw Fault(description: "a pause ends at a whole non-negative time or forever") }
    return .until(Date(timeIntervalSince1970: Double(milliseconds) / 1000))
  }

  private static func entries(_ value: Any?, _ label: String) throws -> [String: Until] {
    guard let value else { return [:] }
    guard let object = value as? [String: Any] else {
      throw Fault(description: "\(label) is not an object")
    }
    var result: [String: Until] = [:]
    for (name, raw) in object {
      guard !name.isEmpty else { throw Fault(description: "\(label) has an empty name") }
      result[name] = try until(raw)
    }
    return result
  }
}
