import CommunicationLineDomain
import CommunicationLineStart
import CommunicationLineWire
import Foundation

/// What the hook says about a session for the session file. The service is not told.
struct SessionFacts {
  let end: TurnEnd?
  let background: BackgroundWork?
  let permissions: PermissionChecks?

  init(_ invocation: Invocation) throws {
    end = try Self.value(invocation, "end")
    background = try Self.value(invocation, "background")
    permissions = try Self.value(invocation, "permissions")
  }

  private static func value<Value: RawRepresentable>(
    _ invocation: Invocation, _ option: String
  ) throws -> Value? where Value.RawValue == String {
    guard let text = invocation.single(option) else { return nil }
    guard let value = Value(rawValue: text) else {
      throw UsageError("--\(option) does not take \"\(text)\"")
    }
    return value
  }
}

extension CommandRunner {
  /// `presence report` to a store also keeps the session file of an agent that a person switched
  /// on. Nothing here changes the report or its exit status.
  func reportPresence(
    _ request: WireRequest, command: Command, invocation: Invocation, socket: String
  ) throws -> Int32 {
    let asJSON = invocation.flags.contains("json")
    let facts = try SessionFacts(invocation)
    guard let store = invocation.single("store") else {
      return try perform(
        request, command: command, asJSON: asJSON, socket: socket, reservation: nil)
    }
    let folder = URL(fileURLWithPath: store, isDirectory: true)
    // Before the report: once a turn runs, no file may still say that it is over, whatever fails.
    if request.arguments["turn"] == .string("busy") { removeSessionFile(request, folder) }
    let status = try perform(
      request, command: command, asJSON: asJSON, socket: socket, reservation: nil)
    do {
      try keepSessionFile(request, facts: facts, socket: socket, folder: folder)
    } catch let failure as CommandFailure {
      standardError("commline: the session file is not written: \(failure.message)")
    } catch {
      standardError("commline: the session file is not written: \(error)")
    }
    return status
  }

  private func removeSessionFile(_ request: WireRequest, _ folder: URL) {
    guard case .string(let session)? = request.arguments["session_id"] else { return }
    do {
      try SessionFiles(storeFolder: folder).remove(sessionID: session)
    } catch {
      standardError("commline: the session file is not removed: \(error)")
    }
  }

  private func keepSessionFile(
    _ request: WireRequest, facts: SessionFacts, socket: String, folder: URL
  ) throws {
    let arguments = request.arguments
    guard case .string(let session)? = arguments["session_id"] else { return }
    if arguments["state"] == .string("ended") { return removeSessionFile(request, folder) }
    let consents = ConsentStore(storeFolder: folder)
    // With nobody switched on, one look for a file that is not there is all this costs.
    guard try !consents.entries().isEmpty else { return }
    guard case .string(let turnName)? = arguments["turn"],
      let turn = TurnState(rawValue: turnName), case .integer(let pid)? = arguments["client_pid"],
      let processID = Int32(exactly: pid), let background = facts.background,
      let permissions = facts.permissions
    else { return }
    let answer = try exchange(
      WireRequest(token: request.token, operation: "whoami"), socket: socket)
    guard case .object(let caller) = answer, case .string(let id)? = caller["principal_id"] else {
      throw CommandFailure(.invalidResponse, "the service did not say who the caller is")
    }
    let files = SessionFiles(storeFolder: folder)
    guard let consent = try consents.entry(of: PrincipalID(id)),
      let process = try environment.processes.process(of: processID)
    else { return try files.remove(sessionID: session) }
    try files.write(
      SessionRecord(
        agent: consent.agent, consent: consent.number, sessionID: session,
        process: ClientProcess(id: processID, startMilliseconds: process.startMilliseconds),
        turn: turn, end: facts.end, since: environment.now(), background: background,
        permissions: permissions, inbox: environment.inboxAddress))
  }
}
