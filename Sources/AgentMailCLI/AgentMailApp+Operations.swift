import AgentMailFileChannel
import AgentMailShared
import AgentMailApplication
import AgentMailDomain
import Foundation

extension AgentMailApp {
  // MARK: - Operations

  func dispatch(_ context: Context) async throws -> RunResult {
    let json = context.invocation.json
    switch context.invocation.command {
    case .status: return try await status(context)
    case .send(let to, let tag, let subject, let bodyFile):
      return try await send(context, to: to, tag: tag, subject: subject, bodyFile: bodyFile)
    case .resend(let mailID):
      do {
        let record = try JSONOutbox(directory: "\(context.stateDir)/outbox").load(mailID: mailID)
        guard let record else { throw SendError.unknownMailID(mailID) }
        if let refusal = context.staleContactsRefusal, isForeignRecipient(record.to, context) {
          return staleSettings(refusal, json: json)
        }
        // Only a copy still to be written to the file mailbox needs fresh settings.
        if let refusal = context.fileSendRefusal, needsOnlyTheMailbox(record) {
          return staleSettings(refusal, json: json)
        }
        let report = try await context.set.resend(
          mailID: mailID, refused: context.fileSendRefusal.map { [.file: $0] } ?? [:])
        return result(
          Renderers.send(
            mailID: mailID, to: record.to, route: record.route, report: report,
            degraded: settingsDegradation(context), json: json),
          report.exitStatus, context)
      } catch let error as SendError {
        return sendFailure(error, json: json)
      }
    case .inbox:
      let report = withSettings(try await context.set.inbox(), context)
      return result(Renderers.inbox(report, json: json), report.exitStatus, context)
    case .read(let key):
      do {
        let report = withSettings(try await context.set.read(key), context)
        return result(Renderers.read(report, json: json), report.exitStatus, context)
      } catch let error as ItemError {
        return itemFailure(error, json: json)
      }
    case .ack(let key):
      do {
        let report = try await context.set.acknowledge(key)
        return result(Renderers.ack(report, json: json), report.exitStatus, context)
      } catch let error as ItemError {
        return itemFailure(error, json: json)
      }
    case .wait(let running, let poll):
      return try await wait(context, running: running, pollSeconds: poll)
    }
  }

  private func needsOnlyTheMailbox(_ record: OutboxRecord) -> Bool {
    RouteTable.route(for: record.route) == [.file]
      && record.results[ChannelID.file.rawValue] != .delivered
  }

  func send(
    _ context: Context, to: String, tag: String, subject: String, bodyFile: String
  ) async throws -> RunResult {
    let json = context.invocation.json
    let peer: Peer
    switch Peer.resolve(to, among: context.settings.peers) {
    case .found(let found): peer = found
    case .unknown: return sendFailure(.unknownPeer(to), json: json)
    case .ambiguous(let options): return sendFailure(.ambiguousPeer(to, options), json: json)
    }
    let body: String
    do {
      body = try readBody(bodyFile)
    } catch {
      return fail("usage", "cannot read the body: \(error)", status: .usage, json: json)
    }
    let foreign = context.settings.isForeign(peer)
    if foreign, let refusal = context.staleContactsRefusal {
      return staleSettings(refusal, json: json)
    }
    if !foreign, let refusal = context.fileSendRefusal {
      return staleSettings(refusal, json: json)
    }
    let mode: Mode =
      foreign ? .commline : (context.resolution.source == .script ? peer.mode ?? .file : .file)
    let route = RouteTable.route(for: mode)
    if route.contains(.file), MailboxParser.containsHeaderLine(body) {
      return fail(
        "usage",
        "a body line starting with \"## \" would create a mailbox header; nothing was sent",
        status: .usage, json: json)
    }
    let mailID = UUID().uuidString.lowercased()
    do {
      let report = try await context.set.send(
        to: to, tag: tag, subject: subject, body: body, mailID: mailID)
      return result(
        Renderers.send(
          mailID: mailID, to: to, route: mode, report: report,
          degraded: settingsDegradation(context), json: json),
        report.exitStatus, context)
    } catch let error as SendError {
      return sendFailure(error, json: json)
    }
  }

  func status(_ context: Context) async throws -> RunResult {
    let report = try await context.set.inbox()
    let snapshot = context.ledger.snapshot()
    var degraded = report.degraded
    if let reason = context.resolution.fallbackReason {
      degraded.insert(
        Degradation(channel: nil, reason: "settings: \(reason), using cached channels"), at: 0)
    }
    var running = false
    do {
      running = try FlockWaiterLock(path: "\(context.stateDir)/waiter.lock").isHeld()
    } catch {
      degraded.append(Degradation(channel: nil, reason: "waiter lock cannot be tested: \(error)"))
    }
    var rows: [ChannelStatus] = []
    for id in ChannelID.allCases where context.settings.configuredChannels.contains(id) {
      let failure = report.degraded.first { $0.channel == id }
      rows.append(
        ChannelStatus(
          id: id, healthy: failure == nil, detail: failure?.reason,
          unhandled: report.items.filter { $0.channels.contains(id) }.count))
    }
    let view = StatusView(
      agent: context.settings.agent, family: context.settings.family, mode: context.settings.mode,
      settingsSource: context.resolution.source.rawValue,
      fallbackReason: context.resolution.fallbackReason,
      channels: rows, waiterRunning: running, ledgerUnreadableLines: snapshot.unreadableLines,
      degraded: degraded)
    context.events.record(
      Event(
        kind: "status_run",
        detail:
          "mode=\(context.settings.mode.rawValue) source=\(context.resolution.source.rawValue)"
      ))
    let status: ExitStatus = degraded.isEmpty ? .ok : .degraded
    return result(Renderers.status(view, json: context.invocation.json), status, context)
  }

  func statusWithoutSettings(_ invocation: Invocation, reason: String, script: String)
    async throws -> RunResult
  {
    let view = StatusView(
      agent: invocation.agent, family: "-", mode: .file, settingsSource: "none",
      fallbackReason: reason,
      channels: [], waiterRunning: false, ledgerUnreadableLines: 0,
      degraded: [Degradation(channel: nil, reason: "settings: \(reason); expected \(script)")])
    return RunResult(
      rendered: Renderers.status(view, json: invocation.json), status: ExitStatus.degraded.rawValue)
  }

  func wait(_ context: Context, running: Bool, pollSeconds: Double?) async throws
    -> RunResult
  {
    let lock = FlockWaiterLock(path: "\(context.stateDir)/waiter.lock")
    if running {
      let held = try lock.isHeld()
      return RunResult(rendered: Rendered(), status: held ? 0 : 1)
    }
    var timings = WaiterTimings()
    if let pollSeconds { timings.pollInterval = .seconds(pollSeconds) }
    let waiter = Waiter(
      set: context.set, source: context.commline, lock: lock,
      state: JSONChannelStateStore(
        path: "\(context.stateDir)/channel-state.json", complain: { context.complaints.add($0) }),
      events: context.events, clock: SystemWallClock(), timings: timings)
    let outcome = try await waiter.run()
    return result(
      Renderers.wait(
        outcome, agent: context.settings.agent, json: context.invocation.json,
        degraded: settingsDegradation(context)),
      outcome.exitStatus, context)
  }

  // MARK: - Helpers

  func settingsDegradation(_ context: Context) -> [Degradation] {
    guard let reason = context.resolution.fallbackReason else { return [] }
    return [Degradation(channel: nil, reason: "settings: \(reason), using cached channels")]
  }

  func withSettings(_ report: InboxReport, _ context: Context) -> InboxReport {
    InboxReport(
      items: report.items, degraded: settingsDegradation(context) + report.degraded,
      unreachable: report.unreachable)
  }

  func withSettings(_ report: ReadReport, _ context: Context) -> ReadReport {
    ReadReport(item: report.item, degraded: settingsDegradation(context) + report.degraded)
  }

  /// Operations that print no degraded list still say that the settings fell back, on stderr.
  func result(_ rendered: Rendered, _ status: ExitStatus, _ context: Context) -> RunResult {
    var rendered = rendered
    switch context.invocation.command {
    case .send, .resend, .ack, .wait:
      if !context.invocation.json {
        for line in settingsDegradation(context) {
          rendered.stderr += "agent-mail: degraded: \(line.reason)\n"
        }
      }
    case .status, .inbox, .read: break
    }
    return RunResult(rendered: rendered, status: status.rawValue)
  }

  func readBody(_ path: String) throws -> String {
    let data = path == "-" ? readStdin() : try Data(contentsOf: URL(fileURLWithPath: path))
    // Not `String(data:encoding:)`: it drops a leading byte order mark, and a body is kept byte for byte.
    guard let text = String(validating: data, as: UTF8.self) else {
      throw UsageError("the body is not valid UTF-8")
    }
    return text
  }
}
