import AgentMailShared
import Foundation

/// Says whether cached settings may still name the file mailbox as the place to send to. They may
/// not once the master file has moved on: a family that retired its mailbox reads it no more.
public struct CachedRouteCheck: Sendable {
  private let master: String
  private let cache: String

  public init(master: String, cache: String) {
    self.master = master
    self.cache = cache
  }

  /// Why nothing may be written to the file mailbox, or `nil` when the cache is still good.
  public func refusal(agent: String) -> String? {
    var masterInfo = stat()
    guard lstat(master, &masterInfo) == 0 else {
      // Without a master there is nothing that could have overtaken the cache.
      return errno == ENOENT ? nil : "\(master) cannot be examined (errno \(errno))"
    }
    var cacheInfo = stat()
    guard lstat(cache, &cacheInfo) == 0 else {
      return "\(cache) cannot be examined (errno \(errno))"
    }
    let changed = masterInfo.st_mtimespec
    let confirmed = cacheInfo.st_mtimespec
    if (changed.tv_sec, changed.tv_nsec) > (confirmed.tv_sec, confirmed.tv_nsec) {
      return "the cached settings are older than \(master)"
    }
    return retired(agent: agent)
  }

  private func retired(agent: String) -> String? {
    let document: [String: Any]
    do {
      let data = try NoFollow.readData(master)
      document = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    } catch {
      return "\(master) cannot be read (\(error))"
    }
    let entry = (document["agents"] as? [String: Any])?[agent] as? [String: Any]
    guard let family = entry?["family"] as? String,
      let settings = (document["families"] as? [String: Any])?[family] as? [String: Any],
      settings["retired"] as? Bool == true
    else { return nil }
    return "the family \(family) has retired its file mailbox"
  }
}
