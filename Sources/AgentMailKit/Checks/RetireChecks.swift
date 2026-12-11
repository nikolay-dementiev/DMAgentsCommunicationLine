import AgentMailAdapters
import AgentMailApplication
import AgentMailDomain
import Foundation

public struct RetireRefusal: Equatable, Sendable {
  public let code: String
  public let agent: String?
  public let detail: String
}

/// The conditions under which a family may give up its file mailbox. Every failing check is
/// reported, not only the first.
public struct RetireChecks: Sendable {
  private let runner: any ProcessRunner
  private let timeout: Duration
  private let nowMs: Int

  public init(runner: any ProcessRunner, timeout: Duration, nowMs: Int) {
    self.runner = runner
    self.timeout = timeout
    self.nowMs = nowMs
  }

  public func refusals(master: MasterFile, family: String) async throws -> [RetireRefusal] {
    let members = master.agents.values.filter { $0.family == family }.sorted { $0.name < $1.name }
    var found: [RetireRefusal] = []

    for agent in members where agent.mode != .commline {
      found.append(
        RetireRefusal(
          code: "not_on_commline", agent: agent.name,
          detail: "\(agent.name) is in mode \(agent.mode.rawValue)"))
    }

    for agent in members where agent.file != nil {
      let complaints = Complaints()
      let count = await AgentActivity.unhandledFileEntries(
        master: master, agent: agent.name, timeout: timeout, complain: { complaints.add($0) })
      guard let count else {
        found.append(
          RetireRefusal(
            code: "file_unreadable", agent: agent.name,
            detail:
              "the file mail of \(agent.name) cannot be read, so it cannot be counted\(complaints.suffix)"
          ))
        continue
      }
      if count > 0 {
        found.append(
          RetireRefusal(
            code: "unhandled_file_entry", agent: agent.name,
            detail: "\(agent.name) has \(count) unhandled file entries"))
      }
    }

    for agent in members where agent.commline != nil {
      let waiting: Int
      do {
        waiting = try await commlinePending(agent: agent, master: master)
      } catch {
        found.append(
          RetireRefusal(
            code: "commline_unreadable", agent: agent.name,
            detail: "the commline copies of \(agent.name) cannot be counted: \(error)"))
        continue
      }
      if waiting > 0 {
        found.append(
          RetireRefusal(
            code: "unacknowledged_copy", agent: agent.name,
            detail: "\(waiting) commline copies of \(agent.name) are still waiting"))
      }
    }

    let window =
      (master.families[family]?.quietWindowSeconds ?? MasterFile.defaultQuietWindowSeconds) * 1000
    let activity = writeActivity(members)
    for problem in activity.unreadable {
      found.append(
        RetireRefusal(
          code: "activity_unreadable", agent: nil,
          detail: "\(problem), so recent writes cannot be ruled out"))
    }
    if let last = activity.latest, nowMs - last < window {
      found.append(
        RetireRefusal(
          code: "quiet_window", agent: nil,
          detail:
            "the mailbox or an outbox was written \((nowMs - last) / 1000) s ago; wait \(window / 1000) s"
        ))
    }
    return found
  }

  private func commlinePending(agent: MasterFile.Agent, master: MasterFile) async throws -> Int {
    let settings: AgentSettings
    do {
      settings = try AgentSettings.parse(try master.viewDocument(for: agent.name))
    } catch {
      throw KitFailure(
        code: "commline_unreadable",
        message: "the settings of \(agent.name) cannot be built: \(error)")
    }
    let complaints = Complaints()
    let stack = ChannelSetBuilder(
      runner: runner, timeout: timeout, complain: { complaints.add($0) }
    )
    .build(settings: settings, events: NoEvents(), routeOverride: nil)
    do {
      guard let channel = stack.commline else {
        throw KitFailure(code: "commline_unreadable", message: "no commline channel")
      }
      return try await channel.pending().count
    } catch {
      throw KitFailure(
        code: "commline_unreachable",
        message:
          "the commline copies of \(agent.name) cannot be counted: \(error)\(complaints.suffix)")
    }
  }

  /// The newest modification time, in milliseconds, of the family's mailbox files and of its
  /// agents' outbox records. A path that exists but cannot be read is returned in `unreadable`
  /// (with the reason), never counted as "no activity". A path that does not exist is no activity.
  private func writeActivity(_ members: [MasterFile.Agent]) -> (
    latest: Int?, unreadable: [String]
  ) {
    var paths = Set(members.compactMap { $0.file?.mailbox })
    var unreadable: [String] = []
    for agent in members {
      let outbox = "\(agent.stateDir)/outbox"
      do {
        for name in try FileManager.default.contentsOfDirectory(atPath: outbox) {
          paths.insert("\(outbox)/\(name)")
        }
      } catch let error as NSError
        where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError
      {
        continue
      } catch {
        unreadable.append("\(outbox) cannot be listed: \(error.localizedDescription)")
      }
    }
    var latest: Int?
    for path in paths.sorted() {
      var info = stat()
      guard lstat(path, &info) == 0 else {
        if errno != ENOENT {
          unreadable.append("\(path) cannot be read: \(String(cString: strerror(errno)))")
        }
        continue
      }
      let milliseconds =
        Int(info.st_mtimespec.tv_sec) * 1000 + Int(info.st_mtimespec.tv_nsec) / 1_000_000
      latest = max(latest ?? milliseconds, milliseconds)
    }
    return (latest, unreadable)
  }
}
