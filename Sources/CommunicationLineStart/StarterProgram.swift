import CommunicationLineApplication
import Foundation

/// What `commline-starter` does, apart from its signals.
public enum StarterProgram {
  /// What the program is given by the machine around it.
  public struct Surroundings {
    let processes: any ProcessInspecting
    let programPath: String
    let isCancelled: () -> Bool
    let pause: (TimeInterval) -> Void
    let output: (String) -> Void
    let complain: (String) -> Void

    public init(
      processes: any ProcessInspecting, programPath: String,
      isCancelled: @escaping () -> Bool, pause: @escaping (TimeInterval) -> Void,
      output: @escaping (String) -> Void, complain: @escaping (String) -> Void
    ) {
      self.processes = processes
      self.programPath = programPath
      self.isCancelled = isCancelled
      self.pause = pause
      self.output = output
      self.complain = complain
    }
  }

  public static func run(arguments: [String], surroundings: Surroundings) -> Int32 { -1 }
}
