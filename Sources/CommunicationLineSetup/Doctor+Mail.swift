import CommunicationLineInstall
import Foundation

/// The mail settings, the instruction files, the hooks and the event logs.
extension Doctor {
  /// What `mail-status` said of one group.
  struct Status {
    let names: Set<String>
    let degraded: [String: [String]]
  }

  private func settingsFolder(_ agent: DoctorRecords.Agent) -> String {
    agent.steps.first { $0.program == "mail-settings" }.flatMap {
      ApplyStoreSteps.option("--settings-dir", $0.arguments)
    } ?? home.appendingPathComponent(".config/agent-mail").path
  }

  /// Per group, or why it cannot be said. `mail-status` reads and changes nothing.
  func mailSettings(_ agents: [DoctorRecords.Agent]) -> [String: Result<Status, ProbeFailure>] {
    var found: [String: Result<Status, ProbeFailure>] = [:]
    for agent in agents where found[agent.group] == nil {
      do {
        let answer = try programs.output(
          of: mailProgram("mail-status"),
          [agent.group, "--json", "--settings-dir", settingsFolder(agent)])
        guard let data = answer.output.data(using: .utf8),
          let document = JSONSpans.value(data) as? [String: Any],
          let rows = document["agents"] as? [[String: Any]],
          let degraded = document["degraded"] as? [[String: Any]]
        else {
          found[agent.group] = .failure(
            ProbeFailure(description: "mail-status gave no report (status \(answer.status))"))
          continue
        }
        var reasons: [String: [String]] = [:]
        for entry in degraded {
          if let name = entry["agent"] as? String, let reason = entry["reason"] as? String {
            reasons[name, default: []].append(reason)
          }
        }
        found[agent.group] = .success(
          Status(names: Set(rows.compactMap { $0["name"] as? String }), degraded: reasons))
      } catch {
        found[agent.group] = .failure(
          ProbeFailure(description: "mail-status cannot be run: \(error)"))
      }
    }
    return found
  }

  func inMailSettings(
    _ agent: DoctorRecords.Agent, statuses: [String: Result<Status, ProbeFailure>]
  ) -> [DoctorCheck] {
    let name = agent.name
    var checks: [DoctorCheck] = []
    let look = ShellLine.of(
      [mailProgram("mail-status"), agent.group, "--settings-dir", settingsFolder(agent)])
    // `mail-status` refuses a group with no agent left, so the settings are read first.
    let gone = isGone(agent)
    if gone {
      return checks + [
        .problem("agent.mail_settings", name, "not in the mail settings", fix: add(agent))
      ] + (agent.onFile ? [mailbox(agent)] : [])
    }
    switch statuses[agent.group] {
    case .success(let status) where !status.names.contains(name):
      checks.append(
        .problem("agent.mail_settings", name, "not in the mail settings", fix: add(agent)))
    case .success(let status):
      if let reasons = status.degraded[name] {
        checks.append(
          .problem(
            "agent.mail_settings", name, reasons.joined(separator: "; "), look: look))
      } else {
        checks.append(entry(agent))
      }
    case .failure(let why):
      checks.append(.problem("agent.mail_settings", name, why.description, look: look))
    case nil:
      checks.append(.problem("agent.mail_settings", name, "its group was not asked", look: look))
    }
    if agent.onFile { checks.append(mailbox(agent)) }
    return checks
  }

  private func isGone(_ agent: DoctorRecords.Agent) -> Bool {
    let path = settingsFolder(agent) + "/agents_settings.json"
    do {
      let data = try files.contents(of: path, limit: 8 << 20)
      let document = JSONSpans.value(data) as? [String: Any]
      guard let agents = document?["agents"] as? [String: Any] else { return false }
      return agents[agent.name] == nil
    } catch {
      // The checks that follow say what is wrong with the file.
      return false
    }
  }

  /// The `add-agent` of the plan, with what apply learned in place of its placeholders.
  private func add(_ agent: DoctorRecords.Agent) -> [String] {
    let name = agent.name
    guard
      var words = agent.steps.first(where: { $0.arguments.starts(with: ["add-agent", name]) })?
        .arguments
    else { return [] }
    if let id = agent.principal {
      let token = layout.storeFolder.appendingPathComponent("agents/\(id).token").path
      words = words.map {
        $0 == "<principal:\(name)>" ? id : $0 == "<token:\(name)>" ? token : $0
      }
      words += ["--binary", layout.clientBinary.path]
    } else if words.contains("--principal") {
      return []
    }
    return [mailProgram("mail-settings")] + words
  }

  /// The entry has to be the one the plan gave: a healthy one that points elsewhere gets mail
  /// that nobody sends to.
  private func entry(_ agent: DoctorRecords.Agent) -> DoctorCheck {
    let name = agent.name
    let path = settingsFolder(agent) + "/agents_settings.json"
    let look = ShellLine.of(
      [mailProgram("mail-status"), agent.group, "--settings-dir", settingsFolder(agent)])
    let document: [String: Any]?
    do {
      document = JSONSpans.value(try files.contents(of: path, limit: 8 << 20)) as? [String: Any]
    } catch {
      return .problem(
        "agent.mail_settings", name, "\(path) cannot be read: \(error)", look: look)
    }
    guard let found = (document?["agents"] as? [String: Any])?[name] as? [String: Any] else {
      return .problem("agent.mail_settings", name, "not in the mail settings", fix: add(agent))
    }
    let words =
      agent.steps.first { $0.arguments.starts(with: ["add-agent", name]) }?.arguments ?? []
    var same = found["family"] as? String == agent.group
    if agent.onFile {
      let file = found["file"] as? [String: Any]
      same =
        same && file?["mailbox"] as? String == ApplyStoreSteps.option("--mailbox", words)
        && file?["role"] as? String == ApplyStoreSteps.option("--role", words)
    } else {
      let commline = found["commline"] as? [String: Any]
      same = same && commline?["principal_id"] as? String == agent.principal
    }
    return same
      ? .ok("agent.mail_settings", name, "mail settings")
      : .problem(
        "agent.mail_settings", name, "the mail settings now point elsewhere than the plan did",
        look: look)
  }

  private func mailbox(_ agent: DoctorRecords.Agent) -> DoctorCheck {
    let name = agent.name
    let words =
      agent.steps.first { $0.arguments.starts(with: ["add-agent", name]) }?.arguments ?? []
    guard let path = ApplyStoreSteps.option("--mailbox", words) else {
      return .problem("agent.mailbox", name, "the plan names no mailbox", look: agent.plan)
    }
    guard files.kind(of: path) == .file, let found = access.access(of: path) else {
      return .problem("agent.mailbox", name, "its mailbox is not there: \(path)")
    }
    if !found.isOwn || found.isWritableByOthers {
      return .problem(
        "agent.mailbox", name, "others can change its mailbox \(path)",
        fix: ["/bin/chmod", "go-w", path])
    }
    return access.canWrite(path)
      ? .ok("agent.mailbox", name, "mailbox")
      : .problem("agent.mailbox", name, "you cannot write its mailbox \(path)")
  }

  func instructions(_ agent: DoctorRecords.Agent) -> [DoctorCheck] {
    guard let file = agent.answers.instructionFile else { return [] }
    let name = agent.name
    let path = URL(fileURLWithPath: file).standardizedFileURL.path
    let link = setupCommand(["link", "--plan", agent.plan])
    guard let intent = agent.link.intents[path], agent.link.done.contains(path) else {
      return [
        .problem(
          "agent.instructions", name, "\(path) was not linked, so it does not look for mail",
          fix: link)
      ]
    }
    let block = Data(intent.added.drop { $0 == 10 || $0 == 13 })
    guard files.kind(of: path) != .absent else {
      return [.problem("agent.instructions", name, "\(path) is not there", fix: link)]
    }
    let data: Data
    do {
      data = try files.contents(of: path, limit: LinkTarget.limit)
    } catch {
      return [
        .problem(
          "agent.instructions", name, "\(path) cannot be read: \(error)",
          look: "make the file readable")
      ]
    }
    let marker = Data(MailBlock.begin.utf8)
    let first = data.range(of: block)
    let again = first.flatMap { data.range(of: block, in: $0.upperBound..<data.endIndex) }
    if first != nil, again == nil {
      return [.ok("agent.instructions", name, "instructions")]
    }
    let what =
      data.range(of: marker) == nil
      ? "the mail section is missing from \(path)" : "the mail section in \(path) was changed"
    // A changed section is not overwritten by link: the person takes it out first.
    return data.range(of: marker) == nil
      ? [.problem("agent.instructions", name, what, fix: link)]
      : [
        .problem(
          "agent.instructions", name, what + ", or is there twice",
          look: "take the section out of the file, then run \(ShellLine.of(link))")
      ]
  }

  /// A mail section nobody's record knows: an agent reads instructions that lead nowhere sure.
  func unknownMarkers(_ agents: [DoctorRecords.Agent]) -> [DoctorCheck] {
    let known = Set(
      agents.compactMap(\.answers.instructionFile).map {
        URL(fileURLWithPath: $0).standardizedFileURL.path
      })
    var candidates: [String] = []
    for path in ClientPaths.all {
      candidates += path.userFiles.map { home.appendingPathComponent($0).path }
      for agent in agents {
        candidates += (path.projectFiles + [ClientPaths.sharedProjectFile]).map {
          agent.answers.folder + "/" + $0
        }
      }
    }
    var seen: Set<String> = []
    var checks: [DoctorCheck] = []
    for path in candidates where !known.contains(path) && seen.insert(path).inserted {
      guard files.kind(of: path) == .file else { continue }
      do {
        let data = try files.contents(of: path, limit: LinkTarget.limit)
        if data.range(of: Data(MailBlock.begin.utf8)) != nil {
          checks.append(
            .problem(
              "instructions.unknown_marker", "Other files",
              "\(path) holds a mail section that no record of setup knows",
              look: "remove the section if nothing needs it"))
        }
      } catch {
        checks.append(
          .problem(
            "instructions.unknown_marker", "Other files", "\(path) cannot be read",
            look: "make the file readable"))
      }
    }
    return checks
  }

  /// Where the bound line has to lead for the hook to reach this agent's mail. The state folder is
  /// not in it: a line made by hand may keep what it has told elsewhere.
  private func reach(of agent: DoctorRecords.Agent) -> [String: String] {
    if let id = agent.principal, !agent.onFile {
      return HookLink.commlineReach(of: agent.name, principal: id, home: home)
        .filter { $0.key != "state_dir" }
    }
    guard
      let added = agent.steps.first(where: { $0.arguments.starts(with: ["add-agent", agent.name]) })
    else { return [:] }
    return ["settings_dir": ApplyStoreSteps.value("--settings-dir", added.arguments)]
  }

  func hook(_ agent: DoctorRecords.Agent) -> [DoctorCheck] {
    guard agent.answers.hook, let client = HookSetup.client(agent.answers.client) else { return [] }
    let name = agent.name
    let setup = HookSetup(home: home, files: files, moved: moved)
    let link = setupCommand(["link", "--plan", agent.plan])
    var checks: [DoctorCheck] = []
    if client == .codex {
      checks.append(
        .notChecked(
          "hook.trust", name, "whether Codex trusts the hook: open Codex and type /hooks"))
    }
    let folder = RealFolder.path(agent.answers.folder)
    if let problem = setup.problem(of: agent.answers, among: [agent.answers]) {
      return checks + [
        .problem("agent.hook", name, "hook: \(problem.why)", look: problem.wayOut)
      ]
    }
    let path = setup.path(of: client)
    // A run that found the entries there already wrote no record of its own for this file.
    let added: [HookSetup.Added]
    do {
      added =
        try agent.hooks.intents[path].flatMap(HookRecord.init)?.added
        ?? HookEntries.of(client, home: home.path).map {
          .init(event: $0.event, made: [], entry: $0.entry)
        }
    } catch {
      return checks + [
        .problem("agent.hook", name, "hook: no entry can be made for this home", look: path)
      ]
    }
    do {
      let line = try WakeBindings.read(home: home, files: files).lines.first {
        $0.client == client.rawValue && $0.folder == folder
      }
      guard line?.name == name else {
        return checks + [
          line.map {
            .problem(
              "agent.hook", name, "\(folder) is bound to \($0.name)",
              look: "unbind that folder with mail-hook, then run \(ShellLine.of(link))")
          } ?? .problem("agent.hook", name, "\(folder) is not bound to it", fix: link)
        ]
      }
      // A key the line does not name has the default of `mail-hook`, as for `setup link`.
      let wrong = reach(of: agent).filter { key, wanted in
        guard let named = line?.fields[key] else { return false }
        return RealFolder.path(named) != RealFolder.path(wanted)
      }.keys.sorted()
      guard wrong.isEmpty else {
        return checks + [
          .problem(
            "agent.hook", name,
            "the binding of \(folder) names another \(wrong.joined(separator: ", ")) than set up",
            look: "unbind that folder with mail-hook, then run \(ShellLine.of(link))")
        ]
      }
      let data = try files.contents(of: path, limit: 1 << 20)
      let hooks =
        (JSONSpans.value(data) as? [String: Any])?["hooks"] as? [String: Any] ?? [:]
      let missing = added.filter { added in
        let wanted = JSONSpans.value(added.entry) as? NSObject
        let list = hooks[added.event] as? [Any] ?? []
        return !list.contains { ($0 as? NSObject) == wanted }
      }
      guard missing.isEmpty else {
        return checks + [
          .problem(
            "agent.hook", name,
            "\(path) no longer holds the entry for \(missing.map(\.event).joined(separator: ", "))",
            fix: link)
        ]
      }
      // `mail-hook check` is not run: it writes into the agent's state folder.
      guard files.kind(of: mailProgram("mail-hook")) == .file else {
        return checks + [
          .problem(
            "agent.hook", name, "mail-hook is not there",
            look: "install the mail programs again")
        ]
      }
      checks.append(.ok("agent.hook", name, "hook"))
    } catch {
      checks.append(
        .problem("agent.hook", name, "the hook cannot be looked at: \(error)", fix: link))
    }
    return checks
  }

  private static let failures: Set<String> = ["wake_channel_failure", "degraded", "hook_skipped"]

  /// The last failure an event log of the agent holds, when it is younger than a day.
  func recentError(_ agent: DoctorRecords.Agent, fineNow: Bool) -> DoctorCheck {
    let name = agent.name
    let words =
      agent.steps.first { $0.arguments.starts(with: ["add-agent", name]) }?.arguments ?? []
    let folders = [
      ApplyStoreSteps.option("--state-dir", words),
      home.appendingPathComponent(".local/state/agent-mail/hook-commline/\(name)").path,
    ].compactMap { $0 }
    let since = (now.timeIntervalSince1970 - 86_400) * 1000
    var last: (at: Double, detail: String)?
    for folder in folders {
      let path = folder + "/events.jsonl"
      guard files.kind(of: path) != .absent else { continue }
      do {
        let data = try files.contents(of: path, limit: 8 << 20)
        for line in data.split(separator: 10) {
          guard let event = JSONSpans.value(Data(line)) as? [String: Any],
            let kind = event["kind"] as? String, Self.failures.contains(kind),
            let at = (event["at_ms"] as? NSNumber)?.doubleValue, at > since, at >= last?.at ?? 0
          else { continue }
          last = (at, event["detail"] as? String ?? kind)
        }
      } catch {
        return .problem(
          "agent.recent_error", name, "\(path) cannot be read: \(error)",
          look: "make the log readable")
      }
    }
    guard let last else { return .ok("agent.recent_error", name, "no error in the last day") }
    let time = Date(timeIntervalSince1970: last.at / 1000).formatted(.iso8601)
    // An error that was overcome is a fact; it is a problem while the agent is degraded.
    return fineNow
      ? .ok("agent.recent_error", name, "last error at \(time), fine since")
      : .problem(
        "agent.recent_error", name, "last error at \(time): \(last.detail)",
        look: "the event log of the agent")
  }
}
