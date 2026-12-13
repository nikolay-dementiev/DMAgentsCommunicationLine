import CommunicationLineDomain
import Foundation
import Testing

private func presence(
  _ coverage: ClientCoverage, _ state: SessionState = .open, _ turn: TurnState = .busy,
  notify: Bool = false
) -> Presence {
  Presence(
    client: "some-client", coverage: coverage, notify: notify, sessionID: "s", state: state,
    turn: turn, process: nil, reportedAt: Date(timeIntervalSince1970: 0))
}

struct ReachCase: CustomTestStringConvertible, Sendable {
  let name: String
  var enabled = true
  var listening = false
  let presence: Presence?
  let expected: Reach

  var testDescription: String { name }
}

/// `reach` is decided by the first line that matches: disabled, a parked waiter, a session that will
/// be shown its mail at the end of its turn, a person who asked to be told, nothing.
struct ReachTests {
  static let cases: [ReachCase] = [
    ReachCase(
      name: "disabled, although listening", enabled: false, listening: true, presence: nil,
      expected: .unreachable),
    ReachCase(
      name: "disabled, although mid-turn", enabled: false,
      presence: presence(.turnEnd, notify: true), expected: .unreachable),
    ReachCase(name: "a parked waiter", listening: true, presence: nil, expected: .wakes),
    ReachCase(
      name: "a parked waiter wins over the end of the turn", listening: true,
      presence: presence(.turnEnd, notify: true), expected: .wakes),
    ReachCase(
      name: "mid-turn with a stop hook", presence: presence(.turnEnd), expected: .turnEnd),
    ReachCase(
      name: "the end of the turn wins over the notification",
      presence: presence(.turnEnd, notify: true), expected: .turnEnd),
    ReachCase(
      name: "idle with a stop hook", presence: presence(.turnEnd, .open, .idle),
      expected: .unreachable),
    ReachCase(
      name: "idle and to be told", presence: presence(.turnEnd, .open, .idle, notify: true),
      expected: .notify),
    ReachCase(
      name: "ended mid-turn", presence: presence(.turnEnd, .ended), expected: .unreachable),
    ReachCase(
      name: "ended and to be told", presence: presence(.turnEnd, .ended, notify: true),
      expected: .notify),
    ReachCase(
      name: "a client that says it wakes, with no waiter parked", presence: presence(.wakes),
      expected: .unreachable),
    ReachCase(
      name: "a client without a hook", presence: presence(.nothing), expected: .unreachable),
    ReachCase(name: "nothing reported", presence: nil, expected: .unreachable),
  ]

  @Test(arguments: cases)
  func test_reach_isTheFirstLineThatMatches(_ entry: ReachCase) {
    let reach = Reach.of(
      isEnabled: entry.enabled, isListening: entry.listening, presence: entry.presence)

    #expect(reach == entry.expected, "\(entry.name)")
  }

  @Test func test_theNamesOnTheWire_areTheOnesOfTheDocuments() {
    #expect(Reach.allCases.map(\.rawValue) == ["wakes", "turn_end", "notify", "none"], "reach")
    #expect(ClientCoverage.allCases.map(\.rawValue) == ["wakes", "turn_end", "none"], "coverage")
    #expect(SessionState.allCases.map(\.rawValue) == ["open", "ended"], "state")
    #expect(TurnState.allCases.map(\.rawValue) == ["busy", "idle"], "turn")
  }
}
