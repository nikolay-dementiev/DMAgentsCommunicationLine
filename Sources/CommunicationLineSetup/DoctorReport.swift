import CommunicationLineWire
import Foundation

/// One thing that was looked at. What could not be looked at is `notChecked`, never `ok`.
public struct DoctorCheck: Equatable, Sendable {
  public enum State: String, Sendable {
    case ok
    case problem
    case notChecked = "not_checked"
  }

  /// Stable; a later check adds an id, never another shape.
  public let id: String
  /// "Programs", "Service" or the name of an agent.
  public let subject: String
  public let state: State
  /// What was found, or why it was not looked at.
  public let text: String
  /// The commands that mend a problem, in the order to run them; empty when none does.
  public let fix: [String]
  /// Where no command mends it: what to look at, in words or with a command that only shows.
  public let look: String

  public init(
    id: String, subject: String, state: State, text: String, fix: [String] = [], look: String = ""
  ) {
    self.look = look
    self.id = id
    self.subject = subject
    self.state = state
    self.text = text
    self.fix = fix
  }

  static func ok(_ id: String, _ subject: String, _ text: String) -> DoctorCheck {
    .init(id: id, subject: subject, state: .ok, text: text)
  }

  /// `fix` is the words of one command; `then` holds those that follow it.
  static func problem(
    _ id: String, _ subject: String, _ text: String, fix: [String] = [], then: [[String]] = [],
    look: String = ""
  ) -> DoctorCheck {
    .init(
      id: id, subject: subject, state: .problem, text: text,
      fix: ([fix] + then).filter { !$0.isEmpty }.map(ShellLine.of), look: look)
  }

  /// What is said of it in one piece, as the JSON document holds it.
  var full: String { look.isEmpty ? text : "\(text) To look at it: \(look)" }

  // What a fault keeps from being looked at is a `problem`; `notChecked` is for what no program
  // can know, and for what hangs on a fault already named.
  static func notChecked(_ id: String, _ subject: String, _ why: String) -> DoctorCheck {
    .init(id: id, subject: subject, state: .notChecked, text: why)
  }
}

/// The checks of one run.
public struct DoctorReport: Equatable, Sendable {
  public let checks: [DoctorCheck]
  /// Said above the checks, such as that nothing was set up by `setup`.
  public let notes: [String]

  /// A round trip sent test messages, so "nothing was changed" would not be true.
  public let sent: Bool

  public init(checks: [DoctorCheck], notes: [String] = [], sent: Bool = false) {
    self.checks = checks
    self.notes = notes
    self.sent = sent
  }

  public var problems: Int { checks.filter { $0.state == .problem }.count }

  public var jsonValue: WireValue {
    .object([
      "version": .integer(1), "result": .string(problems == 0 ? "ok" : "problems"),
      "checks": .array(
        checks.map {
          .object([
            "id": .string($0.id), "subject": .string($0.subject),
            "state": .string($0.state.rawValue), "text": .string($0.full),
            "fix": .array($0.fix.map { .string($0) }),
          ])
        }),
    ])
  }

  /// The screen: one line per subject that is well, each problem with what to run.
  public func lines(clean: (String) -> String) -> [String] {
    var lines = ["commline setup doctor", ""] + notes.map(clean)
    var subjects: [String] = []
    for check in checks where !subjects.contains(check.subject) { subjects.append(check.subject) }
    let width = (subjects.map(\.count).max() ?? 0) + 2
    for subject in subjects {
      let mine = checks.filter { $0.subject == subject }
      let bad = mine.filter { $0.state == .problem }
      let good = mine.filter { $0.state == .ok }
      let head = "  " + clean(subject).padding(toLength: width, withPad: " ", startingAt: 0)
      if bad.isEmpty {
        if good.isEmpty { continue }
        lines.append(head + "ok         " + good.map { clean($0.text) }.joined(separator: ", "))
      } else {
        lines.append(head + "\(bad.count) problem\(bad.count == 1 ? "" : "s")")
        for check in bad {
          lines.append("      " + clean(check.text))
          for (index, command) in check.fix.enumerated() {
            lines.append((index == 0 ? "      To fix: " : "      then:   ") + clean(command))
          }
          if !check.look.isEmpty { lines.append("      To look at it: " + clean(check.look)) }
        }
      }
    }
    let skipped = checks.filter { $0.state == .notChecked }
    if !skipped.isEmpty {
      lines += ["", "Not checked:"]
      lines += skipped.map { "  - \(clean($0.subject)): \(clean($0.text))" }
    }
    let count = problems
    var found = count == 0 ? "No problem found" : "\(count) problem\(count == 1 ? "" : "s")"
    if !skipped.isEmpty {
      found += ", \(skipped.count) thing\(skipped.count == 1 ? "" : "s") not checked"
    }
    lines += [
      "",
      found
        + (sent ? ". Test messages were sent and acknowledged." : ". Nothing was changed."),
    ]
    return lines
  }
}
