import CommunicationLineWire

/// The exit statuses of `commline`. The values are a contract: scripts test them.
public enum CommandExitStatus: Int32, Sendable, CaseIterable {
  case success = 0
  /// The service failed in a way it did not name, or `commline` itself failed.
  case failure = 1
  /// The command line is wrong. Nothing was sent.
  case usage = 2
  /// There is no service on the socket.
  case unreachable = 3
  /// The token is missing from the service's point of view, unknown, revoked or disabled.
  case authentication = 4
  /// The token is valid but the operation is not allowed for it.
  case permission = 5
  case notFound = 6
  case invalidInput = 7
  /// The bytes on the socket were not a valid answer, or the request was not valid.
  case protocolError = 8
  /// `wait` ended without mail.
  case timedOut = 9
  /// The token could not be read from the file or from standard input.
  case tokenInput = 10
  /// `wait --until-mail` found no store folder: commline is not installed here, or was removed.
  case notInstalled = 11
  /// `agent check` found a file that differs, is missing or cannot be read. An outcome, like the
  /// timeout of `wait`: the report is on standard output and nothing is on standard error.
  case filesDiffer = 12
  /// `setup plan` refused its answers file.
  case answersRefused = 13
  /// `setup plan` found that this machine cannot take the answers. Every failed check is listed.
  case planChecksFailed = 14
  /// `setup apply` ran nothing.
  case applyRefused = 15
  /// `setup apply` stopped part of the way; run it again to go on.
  case applyIncomplete = 16
  /// `setup undo` is done and kept something it was to take back. The report names it, on
  /// standard output, and nothing is on standard error.
  case undoKept = 17
  /// `setup doctor` found a problem. The report is on standard output, nothing on standard error.
  case problemsFound = 18

  /// The status of a failure of the given class. Never `success`.
  public init(failureClass: WireErrorClass) {
    switch failureClass {
    case .request: self = .protocolError
    case .authentication: self = .authentication
    case .permission: self = .permission
    case .notFound: self = .notFound
    case .invalidInput: self = .invalidInput
    case .internal: self = .failure
    }
  }
}

extension CommandExitStatus {
  /// What the status means, as `commline --help` prints it. The switch has no default, so a status
  /// added to the enum cannot be left out of the help.
  public var meaning: String {
    switch self {
    case .success: return "success"
    case .failure: return "failed, or the service failed in a way it did not name"
    case .usage: return "the command line is wrong; nothing was sent"
    case .unreachable: return "no service on the socket"
    case .authentication: return "the token is missing, unknown, revoked or disabled"
    case .permission: return "the token is valid but the operation is not allowed for it"
    case .notFound: return "the thing asked for does not exist"
    case .invalidInput: return "the service refused the input"
    case .protocolError: return "the answer on the socket was not a valid answer"
    case .timedOut: return "wait ended without mail"
    case .tokenInput: return "the token could not be read from the file or standard input"
    case .notInstalled: return "wait --until-mail found no store folder: not installed here"
    case .filesDiffer: return "agent check found a file that differs, is missing or cannot be read"
    case .answersRefused: return "setup refused its answers or plan file"
    case .applyRefused: return "setup apply, link or undo changed nothing"
    case .applyIncomplete: return "setup apply, link or undo stopped part of the way"
    case .undoKept: return "setup undo is done and kept something, which it names"
    case .problemsFound: return "setup doctor found a problem, which it names"
    case .planChecksFailed: return "setup plan: this machine did not pass a check"
    }
  }
}

extension CommandExitStatus {
  /// The name of the status in `help --json`: stable, lower case, with underscores. The switch has
  /// no default, so a status added to the enum cannot be left out.
  public var name: String {
    switch self {
    case .success: return "success"
    case .failure: return "failure"
    case .usage: return "usage"
    case .unreachable: return "unreachable"
    case .authentication: return "authentication"
    case .permission: return "permission"
    case .notFound: return "not_found"
    case .invalidInput: return "invalid_input"
    case .protocolError: return "protocol_error"
    case .timedOut: return "timed_out"
    case .tokenInput: return "token_input"
    case .notInstalled: return "not_installed"
    case .filesDiffer: return "files_differ"
    case .answersRefused: return "answers_refused"
    case .applyRefused: return "apply_refused"
    case .applyIncomplete: return "apply_incomplete"
    case .undoKept: return "undo_kept"
    case .problemsFound: return "problems_found"
    case .planChecksFailed: return "plan_checks_failed"
    }
  }
}
