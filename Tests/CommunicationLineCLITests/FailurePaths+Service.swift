import CommunicationLineCLI
import CommunicationLineWire

extension FailurePath {
  struct Boom: Error, CustomStringConvertible {
    var description: String { "boom" }
  }

  private static func call(_ files: FailureFiles) -> [String] {
    ["inbox", "--store", "/s", "--token-file", files.token]
  }

  /// Command lines whose token, or whose file for a new token, cannot be used.
  static func tokens(_ files: FailureFiles) -> [FailurePath] {
    func unread(_ name: String, _ file: String?, _ message: String) -> FailurePath {
      FailurePath(
        name: name,
        arguments: ["inbox", "--store", "/s"] + (file.map { ["--token-file", $0] } ?? []),
        status: .tokenInput, code: "token_input", text: ["commline: \(message)"])
    }
    var otherOwner = unread(
      "token of another user", files.token,
      "the token file \(files.token) belongs to another user")
    otherOwner.userID += 1
    return [
      unread(
        "token file missing", files.missing,
        "cannot read the token file \(files.missing): No such file or directory"),
      unread(
        "token file is a folder", files.folder,
        "the token file \(files.folder) is not a regular file"),
      otherOwner,
      unread(
        "token file open to others", files.looseToken,
        "the token file \(files.looseToken) has mode 644; it must allow only its owner (0600)"),
      unread("token empty", files.emptyToken, "the token is empty"),
      unread(
        "token not supplied", nil,
        "no token: give --token-file <path> or send it on standard input"),
      FailurePath(
        name: "owner token not supplied",
        arguments: ["family", "migrate", "--store", "/s", "--plan", "/p.json"], status: .tokenInput,
        code: "token_input",
        text: ["commline: no token: give --token-file <path> or send it on standard input"]),
      FailurePath(
        name: "new token file exists",
        arguments: ["owner", "init", "--store", "/s", "--token-out", files.token], status: .failure,
        code: "token_file_not_created",
        text: ["commline: cannot create the token file \(files.token): File exists"]),
    ]
  }

  /// Command lines that reach for the service and get no usable answer, or a refusal.
  static func service(_ files: FailureFiles) -> [FailurePath] {
    func failing(
      _ name: String, _ error: any Error & Sendable, _ code: String, _ status: CommandExitStatus,
      _ message: String
    ) -> FailurePath {
      var path = FailurePath(
        name: name, arguments: call(files), status: status, code: code,
        text: ["commline: \(message)"])
      path.answers = { Script([.failure(error)]).next }
      return path
    }
    var tooLong = failing(
      "socket path too long", ServiceConnectionError.pathTooLong("/long"), "socket_path_too_long",
      .failure, "pathTooLong(\"/long\")")
    tooLong.jsonMessage = "the socket path is too long: /long"
    return [
      failing(
        "no service", ServiceConnectionError.unreachable("no socket"), "service_unreachable",
        .unreachable, "the service is not reachable: no socket"),
      failing(
        "not a response", ServiceConnectionError.invalidResponse, "invalid_response",
        .protocolError, "the service answered with something that is not a response"),
      tooLong, failing("another failure", Boom(), "commline_failed", .failure, "boom"),
    ] + refusals(files) + [unnamedMessage(files), noToken(files)] + tokenNotSaved(files)
  }

  /// A credential the service issued and the machine could not keep.
  private static func tokenNotSaved(_ files: FailureFiles) -> [FailurePath] {
    func unsaved(_ name: String, _ command: [String], _ advice: String) -> FailurePath {
      var path = FailurePath(
        name: name, arguments: command + ["--store", "/s", "--token-out", files.newToken],
        status: .failure, code: "token_not_saved",
        text: [
          "commline: the credential was issued but the token could not be saved: no room; \(advice)"
        ])
      path.reserveTokenFile = { FullTokenFile(path: $0) }
      path.answers = { Script([.success(.success(.object(["token": .string("tok-new")])))]).next }
      return path
    }
    return [
      unsaved(
        "owner token not saved", ["owner", "init"],
        "run commline owner recover to get a new owner token"),
      unsaved(
        "token not saved", ["credential", "issue", "p1", "--token-file", files.token],
        "issue a new one"),
    ]
  }

  /// A reserved file that cannot be written.
  private struct FullTokenFile: ReservedTokenFile {
    struct NoRoom: Error, CustomStringConvertible {
      var description: String { "no room" }
    }

    let path: String

    func commit(token _: String) throws { throw NoRoom() }

    func discard() {}
  }

  /// One refusal of each class a wire code can have.
  private static func refusals(_ files: FailureFiles) -> [FailurePath] {
    let cases: [(WireErrorCode, CommandExitStatus)] = [
      (.badRequest, .protocolError), (.unknownToken, .authentication),
      (.ownerRequired, .permission), (.unknownPrincipal, .notFound),
      (.invalidValue, .invalidInput), (.internal, .failure),
    ]
    return cases.map { code, status in
      var path = FailurePath(
        name: "refusal \(code.rawValue)", arguments: call(files), status: status,
        code: code.rawValue,
        text: ["commline: \(code.rawValue): said the service"])
      path.answers = {
        Script([.success(.failure(code: code, message: "said the service"))]).next
      }
      return path
    }
  }

  private static func unnamedMessage(_ files: FailureFiles) -> FailurePath {
    let mailID = "11111111-2222-3333-4444-555555555555"
    var path = FailurePath(
      name: "Mail-Id not honoured",
      arguments: [
        "send", "--to", "p", "--subject", "s", "--body", "b", "--mail-id", mailID,
        "--store", "/s", "--token-file", files.token,
      ], status: .protocolError, code: "mail_id_not_honoured",
      text: [
        "commline: the message was stored under id m1 without the Mail-Id \(mailID): the service "
          + "is older than this commline and does not know Mail-Ids; the message was not sent again"
      ])
    path.answers = { Script([.success(.success(.object(["id": .string("m1")])))]).next }
    return path
  }

  private static func noToken(_ files: FailureFiles) -> FailurePath {
    FailurePath(
      name: "credential answer without a token",
      arguments: ["owner", "init", "--store", "/s", "--token-out", files.newToken],
      status: .protocolError, code: "invalid_response",
      text: ["commline: the service answered without a token"])
  }
}
