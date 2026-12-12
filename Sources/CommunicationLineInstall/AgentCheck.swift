import CommunicationLineWire
import Darwin
import Foundation

/// What one file of an agent is, compared with what the current template produces for it.
public enum CheckedFileState: Equatable, Sendable {
  case same
  /// The bytes differ; `line` is the line of the first byte that does.
  case differs(line: Int)
  case missing
  /// Not read: a link, a file that is not a regular file, a file too large, or a read error.
  case unreadable(String)

  /// The word of the text and of the document.
  public var name: String {
    switch self {
    case .same: return "same"
    case .differs: return "differs"
    case .missing: return "missing"
    case .unreadable: return "unreadable"
    }
  }
}

public struct CheckedFile: Equatable, Sendable {
  public let path: String
  public let state: CheckedFileState
}

public struct AgentCheckReport: Equatable, Sendable, CustomStringConvertible {
  public let principalID: String
  public let family: String
  public let role: String?
  public let name: String
  public let instruction: CheckedFile
  /// Nil when no client was named, so that no command file was looked at.
  public let command: CheckedFile?

  public var allSame: Bool {
    instruction.state == .same && (command?.state ?? .same) == .same
  }

  /// States and paths only: no part of a file is ever printed.
  public var description: String {
    "agent \(principalID); instruction \(instruction.state.name)"
      + (command.map { "; command \($0.state.name)" } ?? "")
  }
}

public enum AgentCheckError: Error, Equatable {
  case serviceRefused(code: String, message: String)
  case unreachable(String)
  case pathTooLong(String)
  case invalidReply(String)
}

extension AgentCheckError {
  /// What the service did, so that the command line can end with the status of its class.
  public var serviceCause: ServiceCause? {
    switch self {
    case .serviceRefused(let code, let message): return .refused(code: code, message: message)
    case .unreachable(let reason): return .unreachable(reason)
    case .pathTooLong(let path): return .pathTooLong(path)
    case .invalidReply(let what): return .invalidReply(what)
    }
  }
}

extension AgentCheckError: CustomStringConvertible {
  public var description: String {
    switch self {
    case .serviceRefused(let code, let message): return "the service refused: \(code): \(message)"
    case .unreachable(let reason): return "the service is not reachable: \(reason)"
    case .pathTooLong(let path):
      return "the socket path is too long and no retry can help: \(path)"
    case .invalidReply(let what): return "the service answered with something unexpected: \(what)"
    }
  }
}

/// Compares the instruction file and the mail command of one agent with what the current
/// templates produce for it. The identity that fills the templates is the service's answer to
/// `whoami`, never the text of a file. It only reads: no file is written, no link is followed, and
/// the one request it makes changes nothing.
public struct AgentCheck {
  /// A file larger than this is not read: the templates are a few hundred bytes.
  static let largestFile = 1 << 20

  private let layout: HostLayout
  private let storeFolder: URL
  private let connect: (String) -> any ServiceConnection

  public init(
    layout: HostLayout, storeFolder: URL, connect: @escaping (String) -> any ServiceConnection
  ) {
    self.layout = layout
    self.storeFolder = storeFolder
    self.connect = connect
  }

  public func check(token: String, client: AgentClient?) throws -> AgentCheckReport {
    let who = try identity(token: token)
    let folder = storeFolder.appendingPathComponent("agents", isDirectory: true)
    let tokenFile = folder.appendingPathComponent("\(who.id).token")
    let request = AgentRequest(family: who.family, role: who.role, name: who.name, client: client)
    let invocation = AgentInstructions.invocation(
      layout: layout, store: storeFolder, tokenFile: tokenFile.path)
    let instruction = Self.compare(
      folder.appendingPathComponent("\(who.id).md"),
      with: AgentInstructions.instructions(
        request: request, id: who.id, tokenFile: tokenFile.path, invocation: invocation))
    let command = client.map { _ in
      Self.compare(
        AgentSetup.commandFile(named: who.name, in: layout),
        with: AgentInstructions.claudeCodeCommand(
          request: request, id: who.id, invocation: invocation))
    }
    return AgentCheckReport(
      principalID: who.id, family: who.family, role: who.role, name: who.name,
      instruction: instruction, command: command)
  }

  // MARK: - Identity

  private struct Identity {
    let id: String
    let family: String
    let role: String?
    let name: String
  }

  private func identity(token: String) throws -> Identity {
    let service = connect(storeFolder.appendingPathComponent(ServiceFiles.socketName).path)
    let response: WireResponse
    do {
      response = try service.exchange(
        WireRequest(token: token, operation: "whoami", arguments: [:]))
    } catch {
      switch ServiceCause.of(connectionError: error) {
      case .refused(let code, let message):
        throw AgentCheckError.serviceRefused(code: code, message: message)
      case .unreachable(let reason): throw AgentCheckError.unreachable(reason)
      case .pathTooLong(let path): throw AgentCheckError.pathTooLong(path)
      case .invalidReply(let what): throw AgentCheckError.invalidReply(what)
      }
    }
    if let failure = response.failure {
      throw AgentCheckError.serviceRefused(code: failure.code.rawValue, message: failure.message)
    }
    guard case .object(let fields)? = response.result, case .string(let kind)? = fields["kind"]
    else { throw AgentCheckError.invalidReply("the whoami answer has no kind") }
    guard kind == "principal" else {
      throw AgentCheckError.serviceRefused(
        code: WireErrorCode.agentRequired.rawValue, message: "a principal token is required")
    }
    func text(_ key: String) throws -> String {
      guard case .string(let value)? = fields[key] else {
        throw AgentCheckError.invalidReply("the whoami answer has no \(key)")
      }
      return value
    }
    let role = fields["role"] == .null ? nil : try text("role")
    return Identity(
      id: try text("principal_id"), family: try text("family"), role: role,
      name: try text("name"))
  }

  // MARK: - Files

  static func compare(_ file: URL, with expected: String) -> CheckedFile {
    CheckedFile(path: file.path, state: state(of: file, expected: Array(expected.utf8)))
  }

  private static func state(of file: URL, expected: [UInt8]) -> CheckedFileState {
    var status = stat()
    if lstat(file.path, &status) != 0 {
      return errno == ENOENT ? .missing : .unreadable(String(cString: strerror(errno)))
    }
    if status.st_mode & S_IFMT == S_IFLNK { return .unreadable("a symbolic link, not followed") }
    // Non-blocking and without following a link, so that a file swapped in after the `lstat`
    // cannot stall the check or lead it out of the folder.
    let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else {
      switch errno {
      case ENOENT: return .missing
      case ELOOP: return .unreadable("a symbolic link, not followed")
      default: return .unreadable(String(cString: strerror(errno)))
      }
    }
    defer { close(descriptor) }
    guard fstat(descriptor, &status) == 0 else {
      return .unreadable(String(cString: strerror(errno)))
    }
    guard status.st_mode & S_IFMT == S_IFREG else { return .unreadable("not a regular file") }
    guard status.st_size <= largestFile else {
      return .unreadable("larger than \(largestFile) bytes")
    }
    switch readAll(descriptor) {
    case .failure(let reason): return .unreadable(reason)
    case .success(let actual):
      guard actual != expected else { return .same }
      return .differs(line: firstDifferenceLine(actual, expected))
    }
  }

  private enum ReadOutcome {
    case success([UInt8])
    case failure(String)
  }

  private static func readAll(_ descriptor: Int32) -> ReadOutcome {
    var bytes: [UInt8] = []
    var chunk = [UInt8](repeating: 0, count: 4096)
    while true {
      let count = read(descriptor, &chunk, chunk.count)
      if count < 0 {
        if errno == EINTR { continue }
        return .failure(String(cString: strerror(errno)))
      }
      if count == 0 { return .success(bytes) }
      bytes.append(contentsOf: chunk[0..<count])
      if bytes.count > largestFile { return .failure("larger than \(largestFile) bytes") }
    }
  }

  /// The line, counted from 1, that holds the first byte at which the two differ; when one is the
  /// start of the other, the line where the shorter one ends.
  static func firstDifferenceLine(_ first: [UInt8], _ second: [UInt8]) -> Int {
    var index = 0
    let common = min(first.count, second.count)
    while index < common && first[index] == second[index] { index += 1 }
    return 1 + first[0..<index].reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
  }
}

// MARK: - Documents

extension CheckedFile {
  var documentValue: WireValue {
    var line: WireValue = .null
    var reason: WireValue = .null
    switch state {
    case .differs(let number): line = .integer(Int64(number))
    case .unreadable(let why): reason = .string(why)
    case .same, .missing: break
    }
    return .object([
      "path": .string(path), "state": .string(state.name), "first_difference_line": line,
      "reason": reason,
    ])
  }

  /// A line for the state and the path under it, then what is known about a difference.
  func textLines(_ label: String) -> [String] {
    var lines = ["\(label): \(state.name)", "  \(path)"]
    switch state {
    case .differs(let number): lines.append("  first difference at line \(number)")
    case .unreadable(let why): lines.append("  reason: \(why)")
    case .same, .missing: break
    }
    return lines
  }
}

extension AgentCheckReport {
  public var jsonValue: WireValue {
    .object([
      "version": .integer(HostDocument.version), "principal_id": .string(principalID),
      "family": .string(family), "role": role.map(WireValue.string) ?? .null,
      "name": .string(name),
      "ok": .bool(allSame), "instruction": instruction.documentValue,
      "command": command?.documentValue ?? .null,
    ])
  }

  public var textLines: [String] {
    instruction.textLines("instruction") + (command?.textLines("command") ?? [])
  }
}
