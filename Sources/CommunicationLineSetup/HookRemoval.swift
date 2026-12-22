import Foundation

/// What taking the hook out of a client file means for the bytes that are there now.
enum HookRemoval: Equatable {
  case nothing
  case delete
  case replace(Data)
  /// Something of ours was changed and the file still runs `mail-hook`.
  case keep

  static func of(
    _ current: Data, record: HookRecord, intent: LinkJournal.Intent, home: String
  ) throws -> HookRemoval {
    let untouched = PlanSteps.hex(current) == intent.after
    if record.client == .copilot {
      return untouched ? .delete : (HookEntries.named(in: current, by: .copilot) ? .keep : .nothing)
    }
    if untouched, record.created { return .delete }
    let entries = try HookEntries.of(record.client, home: home)
    var data = current
    var missing = false
    // In the reverse order of the additions, so that a container made by the first can go.
    for added in record.added.reversed() {
      guard let entry = entries.first(where: { $0.event == added.event }) else { continue }
      do {
        data = try HookFile.removing(
          entry.entry, from: .init(data: data, made: added.made), event: added.event)
      } catch HookFile.Refusal.entryNotAlone {
        missing = true
      }
    }
    if missing, HookEntries.named(in: data, by: record.client) { return .keep }
    return data == current ? .nothing : .replace(data)
  }
}
