import AgentMailDomain
import AgentMailKit
import AgentMailWakeState
import Foundation

/// The commline mail of every watched store: one listing per store, read with the read-only
/// observer token, never with the token of an agent.
public struct ListSource: RowSource {
  private let master: MasterFile
  private let directory: any CommlineDirectory

  public init(master: MasterFile, directory: any CommlineDirectory) {
    self.master = master
    self.directory = directory
  }

  public func read() async -> SourceReading {
    var reading = SourceReading()
    let agents = master.agents.values.filter {
      $0.commline != nil && master.families[$0.family] != nil
    }
    let stores = Dictionary(grouping: agents) { $0.commline?.store ?? "" }
    for store in stores.keys.sorted() {
      let group = stores[store] ?? []
      let families = Set(group.map(\.family)).sorted()
      let source = "commline:" + families.joined(separator: ",")
      let tokens = Set(families.compactMap { master.families[$0]?.observerTokenFile }).sorted()
      guard let token = tokens.first,
        let channel = group.sorted(by: { $0.name < $1.name }).first?.commline
      else {
        reading.problems.append(
          SourceProblem(
            source: source, category: "no_observer_token", detail: families.joined(separator: ", "))
        )
        continue
      }
      if tokens.count > 1 {
        reading.problems.append(
          SourceProblem(
            source: source, category: "observer_token_conflict",
            detail: families.joined(separator: ", ")))
      }
      do {
        let listed = try await directory.principals(
          family: nil, channel: channel, observerTokenFile: token)
        var found = rows(of: listed, families: families)
        do {
          let states = try await directory.startStates(channel: channel)
          for index in found.indices {
            found[index].starting = states.of(found[index].key).state == "ready"
          }
        } catch {
          // Without it the person is told as before, so this is a note and no problem.
          let category = (error as? KitFailure)?.code ?? "commline_failed"
          reading.notes.append("whether sessions are about to be woken is not known: \(category)")
        }
        reading.rows += found.prefix(WakeLimits.rows)
        if found.count > WakeLimits.rows {
          // Agents past the cap are not watched; that is said, not hidden.
          reading.problems.append(
            SourceProblem(
              source: source, category: "rows_truncated", detail: families.joined(separator: ", ")))
        }
      } catch let failure as KitFailure {
        reading.problems.append(
          SourceProblem(
            source: source, category: failure.code, detail: families.joined(separator: ", ")))
      } catch {
        reading.problems.append(
          SourceProblem(
            source: source, category: "commline_failed", detail: families.joined(separator: ", ")))
      }
    }
    return reading
  }

  private func rows(of listed: [PrincipalInfo], families: [String]) -> [SourceRow] {
    let watched = Set(families)
    return listed.filter { $0.enabled && watched.contains($0.family) }.map {
      principal in
      let open = principal.session?.state == "open"
      let reported = principal.session.map {
        Date(timeIntervalSince1970: Double($0.reportedAtMs) / 1000)
      }
      let delivery: Delivery
      switch (principal.reach, reported) {
      case ("wakes", _): delivery = .wakes
      case ("turn_end", let time?): delivery = .turnEnd(reportedAt: time)
      default: delivery = .nothing
      }
      return SourceRow(
        key: principal.id, name: principal.name, family: principal.family, source: "commline",
        pending: principal.pending, delivery: delivery, client: principal.session?.client,
        sessionOpen: open, busySince: open && principal.session?.turn == "busy" ? reported : nil)
    }
  }
}
