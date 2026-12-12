import AgentMailApplication
import Foundation

public struct SystemWallClock: WallClock {
  public init() {}

  public func nowMs() -> Int64 {
    Int64((Date().timeIntervalSince1970 * 1000).rounded())
  }
}
