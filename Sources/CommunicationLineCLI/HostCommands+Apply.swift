import CommunicationLineSetup
import Foundation

public enum ForegroundProgram {
  public static func run(_ path: String, _ arguments: [String]) throws -> Int32 { -1 }
}

extension SystemHostCommands {
  public func apply(
    home: String?, planFile: String, ownerToken: (String) throws -> String, asJSON: Bool
  ) throws -> [String] { [] }
}
