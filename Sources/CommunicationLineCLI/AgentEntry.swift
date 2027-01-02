/// The entry point of one agent.
public struct AgentEntry {
  private let runner: CommandRunner

  public init(runner: CommandRunner) { self.runner = runner }

  public func run(_ arguments: [String]) -> Int32 { CommandExitStatus.success.rawValue }
}
