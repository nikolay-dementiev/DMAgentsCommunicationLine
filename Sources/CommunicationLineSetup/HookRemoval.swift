import Foundation

/// What taking the hook out of a client file means for the bytes that are there now.
struct HookRemoval: Equatable {
  enum Action: Equatable {
    case nothing
    case delete
    case replace(Data)
  }

  /// What is done to the file: only what is ours is cut.
  let action: Action
  /// Something in it may still run `mail-hook` afterwards; a file that cannot be read counts.
  let stillRuns: Bool

  static func of(
    _ current: Data, record: HookRecord, intent: LinkJournal.Intent
  ) -> HookRemoval {
    let untouched = PlanSteps.hex(current) == intent.after
    if untouched, record.created || record.client == .copilot {
      return HookRemoval(action: .delete, stillRuns: false)
    }
    if record.client == .copilot {
      return HookRemoval(action: .nothing, stillRuns: HookEntries.named(in: current))
    }
    var data = current
    // In the reverse order of the additions, so that a container made by the first can go.
    for added in record.added.reversed() {
      do {
        data = try HookFile.removing(
          added.entry, from: .init(data: data, made: added.made), event: added.event)
      } catch {
        // Not there exactly once, or the file is nothing this can cut from: it is left as it is.
        continue
      }
    }
    return HookRemoval(
      action: data == current ? .nothing : .replace(data),
      stillRuns: HookEntries.named(in: data))
  }
}
