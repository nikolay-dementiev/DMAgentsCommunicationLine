import CommunicationLineInstall
import Foundation

/// The Codex part of `setup link`. Codex runs commands in a sandbox that blocks the connection to
/// the service. For each Codex agent on commline a rule can let one command run outside it:
/// `commline-agent` with that agent's store and key, under a link whose path has no space.
struct CodexLink {
  struct Access: Equatable {
    let agent: String
    let principal: String
    /// The first words of every command of this agent, and all that the rule fixes.
    let words: [String]
    let rulePath: String

    /// As an agent types it. The program stands without quotes: Codex does not match a rule
    /// against a quoted one.
    var command: String {
      ([words[0]] + words.dropFirst().map { ShellLine.of([$0]) }).joined(separator: " ")
    }

    func rule() throws -> Data {
      let encoder = JSONEncoder()
      // A JSON string is a string of the rule language too.
      encoder.outputFormatting = [.withoutEscapingSlashes]
      let pattern = try words.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
      return Data(
        """
        # Written by `commline setup link`; `commline setup undo` removes it.
        prefix_rule(
            pattern = [\(pattern.joined(separator: ", "))],
            decision = "allow",
        )

        """.utf8)
    }
  }

  let home: URL
  let files: any FileProbe
  let writer: any PersonFiles
  let clean: (String) -> String

  private var layout: HostLayout { HostLayout(home: home) }
  var link: String { layout.agentEntryLink.path }

  /// Whether a rule can name the program at this path: the word needs no quotes.
  static func canName(_ path: String) -> Bool { ShellLine.of([path]) == path }
  private var program: String { layout.agentEntryBinary.path }

  /// The access each Codex agent with a principal can be given. None when the path of the link
  /// would need quoting, which a rule cannot name.
  func access(_ saved: SavedPlan, principals: [String: String], moved: Set<ClientID>) throws
    -> [Access]
  {
    guard !moved.contains(.codex), Self.canName(link) else { return [] }
    let agents = try SetupAnswers.parse(saved.answers).groups.flatMap(\.agents)
    return agents.compactMap { agent in
      guard agent.client == .codex, let principal = principals[agent.name] else { return nil }
      return Self.access(home: home, agent: agent.name, principal: principal)
    }
  }

  static func access(home: URL, agent: String, principal: String) -> Access {
    let layout = HostLayout(home: home)
    let store = layout.storeFolder.path
    return Access(
      agent: agent, principal: principal,
      words: [
        layout.agentEntryLink.path, "--store", store, "--token-file",
        "\(store)/agents/\(principal).token",
      ],
      rulePath: home.appendingPathComponent(".codex/rules/commline-\(principal).rules").path)
  }

  // MARK: - The link

  /// Whether the link is still to be made.
  /// - Throws: when something else is at its path.
  func linkIsMissing() throws -> Bool {
    switch files.kind(of: link) {
    case .absent: return true
    case .link
    where (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) == program:
      return false
    default:
      throw ApplyRefused(
        code: "target_linked",
        reason: "\(clean(link)) is there and is not the link setup makes; move it aside")
    }
  }

  /// Makes the link if it is not there, and records that this plan uses it.
  func makeLink(planSHA256: String) throws {
    let missing = try linkIsMissing()
    let journal = try open(planSHA256)
    guard missing || !journal.state.done.contains(link) else { return }
    try journal.intend(
      .init(
        path: link, agent: "codex", added: Data(program.utf8), before: "absent",
        after: PlanSteps.hex(Data(program.utf8)), temporary: ""))
    if missing {
      try FileManager.default.createDirectory(
        atPath: (link as NSString).deletingLastPathComponent, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: program)
    }
    try journal.done(link)
  }

  // MARK: - The rules

  /// The accesses whose rule is not there. A rules file that holds anything else is the person's
  /// now and is left alone.
  func unruled(_ access: [Access]) -> [Access] {
    access.filter { files.kind(of: $0.rulePath) == .absent }
  }

  func question(_ access: [Access], short: (String) -> String) -> String {
    var lines = [
      "Codex runs commands in a sandbox that blocks the connection to commline.",
      "A rule lets one command run outside it: \(short(link)), with the key of one agent.",
      "It sends, lists, reads, acknowledges and waits for that agent's mail, and nothing else.",
      "",
    ]
    lines += access.map {
      "  new     \(short($0.rulePath))   (for \"\(clean($0.agent))\")"
    }
    // An agent with no instruction file and no hook learns its command nowhere else.
    lines += ["", "The words such an agent starts its commands with:"]
    lines += access.map { "  " + clean($0.command) }
    return (lines + ["", "Add it? [Y/n] "]).joined(separator: "\n")
  }

  /// Returns the files written.
  func writeRules(_ access: [Access], planSHA256: String) throws -> [String] {
    let journal = try open(planSHA256)
    for one in access {
      let data = try one.rule()
      let temporary = ".commline-link-\(UUID().uuidString.prefix(8)).tmp"
      try journal.intend(
        .init(
          path: one.rulePath, agent: one.agent, added: data, before: "absent",
          after: PlanSteps.hex(data), temporary: temporary))
      try FileManager.default.createDirectory(
        atPath: (one.rulePath as NSString).deletingLastPathComponent,
        withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      do {
        try writer.write(data, to: one.rulePath, over: nil, temporary: temporary)
      } catch PersonFileWriter.Failure.changed {
        throw ApplyIncomplete(
          reason: "\(clean(one.rulePath)) appeared before it was written; run it again")
      }
      try journal.done(one.rulePath)
    }
    return access.map(\.rulePath)
  }

  private func open(_ planSHA256: String) throws -> LinkJournal {
    do {
      return try LinkJournal.open(planSHA256: planSHA256, home: home, kind: "codex")
    } catch {
      throw ApplyRefused(code: "record_unusable", reason: "the record of the rules: \(error)")
    }
  }

  /// What a run that was cut off left beside a rules file goes.
  func finishEarlierRun(planSHA256: String) throws {
    let url = LinkJournal.url(planSHA256, home: home, kind: "codex")
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    let journal = try open(planSHA256)
    try Temporaries.require(try Temporaries.remove(journal.state, clean: clean))
  }

  /// For `--print`: what to make by hand.
  func printed(_ access: [Access]) throws -> [String] {
    guard !access.isEmpty else { return [] }
    var lines = ["ln -s \(HookLink.word(program)) \(HookLink.word(link))", ""]
    for one in access {
      lines.append(clean(one.rulePath))
      lines += String(decoding: try one.rule(), as: UTF8.self)
        .split(separator: "\n").map { "  " + clean(String($0)) }
    }
    return lines
  }
}
