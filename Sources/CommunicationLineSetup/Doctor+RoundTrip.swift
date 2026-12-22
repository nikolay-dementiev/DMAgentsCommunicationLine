import CommunicationLineInstall
import Foundation

/// One test message to each agent, sent, read and acknowledged with the agents' own tokens, so
/// that nothing stays pending. It writes mail, so a person says yes first.
extension Doctor {
  private static let subject = "setup doctor"
  private static let body = "A test message of commline setup doctor."

  private struct Trip {
    let agent: DoctorRecords.Agent
    /// The peer that sends to an agent on a mailbox file.
    let sender: DoctorRecords.Agent?
  }

  public func roundTrip(prompt: any ConsentPrompt, clean: (String) -> String) throws
    -> [DoctorCheck]
  {
    let agents = try DoctorRecords.read(home: home).agents
    let trips = agents.map { agent in
      Trip(
        agent: agent,
        sender: agent.onFile
          ? agents.first { $0.onFile && $0.group == agent.group && $0.name != agent.name } : nil)
    }
    let possible = trips.filter {
      $0.agent.onFile ? $0.sender != nil : $0.agent.principal != nil
    }
    let skipped = trips.filter { trip in
      !possible.contains { $0.agent.name == trip.agent.name }
    }.map {
      DoctorCheck.notChecked(
        "agent.round_trip", $0.agent.name, "no one can send it a test message")
    }
    guard !possible.isEmpty else { return skipped }
    guard prompt.isInteractive else {
      throw ApplyRefused(code: "no_terminal", reason: "run it yourself in a terminal")
    }
    var lines = ["--round-trip sends one test message, \"\(Self.subject)\", to each of:", ""]
    lines += possible.map { trip in
      "  \(clean(trip.agent.name))"
        + (trip.sender.map { " (from \(clean($0.name)))" } ?? " (from itself)")
    }
    lines += [
      "", "Each is read and acknowledged at once. A mailbox file keeps the lines for good,",
      "and a session that is open may be woken by it.", "", "Send them? [y/N] ",
    ]
    let answer = prompt.ask(lines.joined(separator: "\n"))?.lowercased()
    guard answer == "y" || answer == "yes" else {
      throw ApplyRefused(code: "declined", reason: "not confirmed")
    }
    return skipped
      + possible.map { trip in
        do {
          if let sender = trip.sender {
            try throughMailbox(trip.agent, from: sender)
          } else {
            try throughCommline(trip.agent)
          }
          return .ok("agent.round_trip", trip.agent.name, "a test message arrived")
        } catch {
          return .problem(
            "agent.round_trip", trip.agent.name, "a test message did not arrive: \(error)")
        }
      }
  }

  private func succeed(_ program: String, _ arguments: [String]) throws -> String {
    let answer = try programs.output(of: program, arguments)
    guard answer.status == 0 else {
      let name = URL(fileURLWithPath: program).lastPathComponent
      let step = arguments.first { !$0.hasPrefix("-") && !$0.hasPrefix("/") } ?? ""
      throw ProbeFailure(description: "\(name) \(step) was refused")
    }
    return answer.output
  }

  /// A message that was sent and not acknowledged stays pending, so it is named.
  private func named(_ message: String, _ work: () throws -> Void) throws {
    do {
      try work()
    } catch {
      throw ProbeFailure(description: "\(error); message \(message) is still pending")
    }
  }

  private func throughCommline(_ agent: DoctorRecords.Agent) throws {
    guard let id = agent.principal else { throw ProbeFailure(description: "no principal") }
    let token = layout.storeFolder.appendingPathComponent("agents/\(id).token").path
    let words = ["--store", layout.storeFolder.path, "--token-file", token]
    let message = try succeed(
      layout.clientBinary.path,
      words + ["send", "--to", id, "--subject", Self.subject, "--body", Self.body]
    ).trimmingCharacters(in: .whitespacesAndNewlines)
    try named(message) {
      _ = try succeed(layout.clientBinary.path, words + ["read", message])
      _ = try succeed(layout.clientBinary.path, words + ["acknowledge", message])
    }
  }

  private func throughMailbox(_ agent: DoctorRecords.Agent, from sender: DoctorRecords.Agent)
    throws
  {
    let settings =
      agent.steps.first { $0.program == "mail-settings" }.flatMap {
        ApplyStoreSteps.option("--settings-dir", $0.arguments)
      } ?? home.appendingPathComponent(".config/agent-mail").path
    let body = FileManager.default.temporaryDirectory
      .appendingPathComponent("doctor-\(UUID().uuidString.prefix(8)).txt")
    try Data((Self.body + "\n").utf8).write(to: body)
    defer { unlink(body.path) }
    let subject = "\(Self.subject) \(UUID().uuidString.prefix(8))"
    let program = mailProgram("agent-mail")
    let who = { (name: String) in ["--as", name, "--settings-dir", settings] }
    _ = try succeed(
      program,
      who(sender.name) + [
        "send", "--to", agent.name, "--tag", "INFO", "--subject", subject, "--body-file",
        body.path,
      ])
    let inbox = try succeed(program, who(agent.name) + ["--json", "inbox"])
    let items = (JSONSpans.value(Data(inbox.utf8)) as? [String: Any])?["items"] as? [[String: Any]]
    guard let key = items?.first(where: { $0["subject"] as? String == subject })?["key"] as? String
    else { throw ProbeFailure(description: "it is not in the inbox") }
    try named(key) {
      _ = try succeed(program, who(agent.name) + ["read", key])
      _ = try succeed(program, who(agent.name) + ["ack", key])
    }
  }
}
