import AgentMailAdapters
import AgentMailWakeState
import Foundation

/// `mail-wake-state.json`: counts and times, private to the caller. A file that cannot be trusted
/// or understood is an empty state, and the caller is told so with a fixed word.
public struct WakeStateStore: Sendable {
  public let path: String
  private let callerID: UInt32

  public init(path: String, callerID: UInt32 = getuid()) {
    self.path = path
    self.callerID = callerID
  }

  public func load() -> (state: WakeState, note: String?) {
    do {
      guard try NoFollow.exists(path) else { return (WakeState(), nil) }
      try FileTrust.check(path: path, kind: .regularFile, label: "state", callerID: callerID)
      var info = stat()
      guard lstat(path, &info) == 0, info.st_size <= WakeLimits.stateBytes else {
        return (WakeState(), "state_reset")
      }
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .millisecondsSince1970
      let state = try decoder.decode(WakeState.self, from: NoFollow.readData(path))
      guard state.version == 1 else { return (WakeState(), "state_reset") }
      return (state, nil)
    } catch {
      return (WakeState(), "state_reset")
    }
  }

  public func save(_ state: WakeState) throws {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .millisecondsSince1970
    encoder.outputFormatting = [.sortedKeys]
    try AtomicFile.replace(path: path, with: encoder.encode(state))
  }
}

/// A short log of categories and source names: never a title, a body or a message. When it is
/// full it starts again from its newest half.
public struct WakeLog: Sendable {
  public let path: String
  private let limit: Int

  public init(path: String, limit: Int = WakeLimits.logBytes) {
    self.path = path
    self.limit = limit
  }

  public func record(category: String, source: String, at time: Date) {
    let line = "\(Int(time.timeIntervalSince1970)) \(category) \(source)\n"
    do {
      var existing = (try? NoFollow.readData(path)) ?? Data()
      existing.append(Data(line.utf8))
      if existing.count > limit {
        let kept = existing.suffix(limit / 2)
        let start = kept.firstIndex(of: 0x0A).map { kept.index(after: $0) } ?? kept.startIndex
        existing = Data(kept[start...])
      }
      try AtomicFile.replace(path: path, with: existing)
    } catch {
      FileHandle.standardError.write(Data("mail-wake: the log cannot be written\n".utf8))
    }
  }
}
