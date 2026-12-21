import Foundation

/// Turns answers and what discovery found into a plan, or says every check that failed.
public struct SetupPlanner {
  private let home: URL
  private let discovery: DiscoveryReport

  public init(home: URL, discovery: DiscoveryReport) {
    self.home = home
    self.discovery = discovery
  }

  public func plan(
    _ answers: SetupAnswers, data: Data, existing: ExistingAccess, planPath: String
  ) throws -> SetupPlan {
    throw PlanRefused(failures: [])
  }
}
