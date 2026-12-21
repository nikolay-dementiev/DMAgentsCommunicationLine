import Foundation

/// A plan that was run in part. It is made again from the machine as it was before the run, so
/// that only what someone else changed shows.
public struct ResumedRun: Sendable {
  public init(saved: SavedPlan, journal: ApplyJournal.State) {}

  public func asBefore(_ report: DiscoveryReport) -> DiscoveryReport { report }

  public func files(_ files: any FileProbe) -> any FileProbe { files }

  public func changedFiles(_ files: any FileProbe) -> [String] { [] }

  public static func hash(of path: String, files: any FileProbe) throws -> String? {
    guard files.kind(of: path) != .absent else { return nil }
    return PlanSteps.hex(try files.contents(of: path, limit: 8 << 20))
  }
}
