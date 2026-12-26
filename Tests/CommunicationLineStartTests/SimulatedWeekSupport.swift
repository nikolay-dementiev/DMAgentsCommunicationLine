import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineService
import CommunicationLineStart
import CommunicationLineWire
import Foundation

// MARK: - What the simulated week stands on

struct SimulationError: Error, CustomStringConvertible {
  let description: String
}

struct InProcess: ServiceConnection {
  let dispatcher: RequestDispatcher

  func exchange(_ request: WireRequest) throws -> WireResponse { dispatcher.handle(request) }
}

/// The wall clock and the time that passed, both moved by hand.
final class SimulatedClock: WallClock, ElapsedTimeSource, @unchecked Sendable {
  private var instant = Date(timeIntervalSince1970: 1_800_000_000)

  func now() -> Date { instant }
  func elapsed() -> TimeInterval { instant.timeIntervalSince1970 }
  func move(to date: Date) { instant = date }
}

final class SimulatedProcesses: ProcessInspecting, @unchecked Sendable {
  private var running: Set<Int32> = []

  func add(_ id: Int32) { running.insert(id) }
  func remove(_ id: Int32) { running.remove(id) }

  func process(of id: Int32) throws -> RunningProcess? {
    running.contains(id)
      ? RunningProcess(startMilliseconds: Int64(id), userID: UInt32(geteuid())) : nil
  }
}

final class SimulatedFiles: StartJournal, StartStateWriting, StartLogging {
  var reboots = 0
  var states: [PrincipalID: AgentStatus] = [:]
  private var noted: Int64?

  func read() -> Int64? { noted }
  func write(_ start: Int64) throws { noted = start }
  func clear() throws { noted = nil }
  func write(_ states: [PrincipalID: AgentStatus]?, stopped: Bool, at: Date) throws {
    self.states = states ?? [:]
  }
  func note(_ category: String, agent: PrincipalID?, start: Int64?) {}
}

/// The same numbers for the same seed, on every machine.
struct SplitMix {
  var state: UInt64

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return value ^ (value >> 31)
  }
}
