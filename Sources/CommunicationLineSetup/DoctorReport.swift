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
  /// The command that mends a problem; empty when there is nothing to run.
  public let fix: String

  public init(id: String, subject: String, state: State, text: String, fix: String = "") {
    self.id = id
    self.subject = subject
    self.state = state
    self.text = text
    self.fix = fix
  }

  static func ok(_ id: String, _ subject: String, _ text: String) -> DoctorCheck {
    .init(id: id, subject: subject, state: .ok, text: text)
  }

  static func problem(_ id: String, _ subject: String, _ text: String, fix: String = "")
    -> DoctorCheck
  {
    .init(id: id, subject: subject, state: .problem, text: text, fix: fix)
  }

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
            "state": .string($0.state.rawValue), "text": .string($0.text), "fix": .string($0.fix),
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
          if !check.fix.isEmpty { lines.append("      To fix: " + clean(check.fix)) }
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
