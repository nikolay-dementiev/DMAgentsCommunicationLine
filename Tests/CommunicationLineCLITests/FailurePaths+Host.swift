import CommunicationLineCLI
import CommunicationLineInstall
import CommunicationLineSetup
import CommunicationLineWire

extension FailurePath {
  private struct Refused: Error, CustomStringConvertible {
    var description: String { "refused for a reason" }
  }

  /// The ways `wait --until-mail` ends without mail.
  static func waiter(_ files: FailureFiles) -> [FailurePath] {
    func ending(
      _ name: String, _ steps: [Result<WireResponse, any Error>], _ code: String,
      _ status: CommandExitStatus, _ lines: [String], storeGone: Bool = false
    ) -> FailurePath {
      var path = FailurePath(
        name: name,
        arguments: ["wait", "--until-mail", "--store", "/s", "--token-file", files.token],
        status: status, code: code, text: lines.map { "commline: \($0)" })
      path.missingFolders = storeGone ? ["/s"] : []
      let script = steps
      path.answers = { Script(script).next }
      return path
    }
    let gone = "not installed here: the store folder /s does not exist"
    let refusal = Result<WireResponse, any Error>.success(
      .failure(code: .unknownToken, message: "bad"))
    let away = Result<WireResponse, any Error>.failure(
      ServiceConnectionError.unreachable("no socket"))
    return [
      ending(
        "waiter refused", [refusal], "unknown_token", .authentication, ["unknown_token: bad"]),
      ending(
        "store gone, no service", [away], "not_installed", .notInstalled, [gone], storeGone: true),
      ending(
        "store gone, no response", [.failure(ServiceConnectionError.invalidResponse)],
        "not_installed", .notInstalled, [gone], storeGone: true),
      ending(
        "waiter socket path too long", [.failure(ServiceConnectionError.pathTooLong("/long"))],
        "socket_path_too_long", .failure,
        ["the socket path is too long and waiting longer will not help: /long"]),
      ending("waiter, another failure", [.failure(Boom())], "commline_failed", .failure, ["boom"]),
      ending(
        "waiter retries, then is refused", [away, refusal], "unknown_token", .authentication,
        ["the service is not reachable, trying again: no socket", "unknown_token: bad"]),
    ]
  }

  /// The host commands that fail on the machine.
  static func host(_ files: FailureFiles) -> [FailurePath] {
    func failed(_ command: [String], _ extra: [String] = []) -> FailurePath {
      let name = command.joined(separator: " ")
      var path = FailurePath(
        name: "\(name) fails", arguments: command + extra, status: .failure,
        code: "host_command_failed", text: ["commline: \(name) failed: refused for a reason"])
      path.host = { FakeHost(result: .failure(Refused())) }
      return path
    }
    let owner = ["--store", "/s", "--token-file", files.token]
    var plan = FailurePath(
      name: "plan refused",
      arguments: ["family", "migrate", "--plan", "/p.json"] + owner, status: .usage,
      code: "plan_refused",
      text: [
        "commline: family migrate: /p.json: agents[1].name: must not be empty",
        "commline: see commline family migrate --help",
      ])
    plan.host = {
      FakeHost(
        result: .failure(
          FamilyPlanError(file: "/p.json", field: "agents[1].name", reason: "must not be empty")))
    }
    let setup = ["setup", "plan", "--answers", "/a.json", "--out", "/p.json"]
    var refusedAnswers = FailurePath(
      name: "answers refused", arguments: setup, status: .answersRefused, code: "answers_refused",
      text: ["commline: setup plan: unknown_field: /a.json: extra: is not a field of the answers"])
    refusedAnswers.host = {
      FakeHost(
        result: .failure(
          AnswersRefusal(
            code: .unknownField, field: "extra", reason: "is not a field of the answers")))
    }
    refusedAnswers.jsonMessage = "/a.json: extra: is not a field of the answers"
    var checks = FailurePath(
      name: "plan checks failed", arguments: setup, status: .planChecksFailed,
      code: "plan_checks_failed",
      text: ["commline: setup plan: agent_exists: writer: is there"])
    checks.jsonMessage = "1 check(s) failed"
    checks.host = {
      FakeHost(
        result: .failure(
          PlanRefused(failures: [
            CheckFailure(code: .agentExists, field: "writer", reason: "is there")
          ])))
    }
    let apply = ["setup", "apply", "--plan", "/p.json"]
    var refusedApply = FailurePath(
      name: "apply refused", arguments: apply, status: .applyRefused, code: "apply_refused",
      text: ["commline: setup apply: declined: /p.json: not confirmed; nothing was changed"])
    refusedApply.jsonMessage = "/p.json: not confirmed; nothing was changed"
    refusedApply.host = {
      FakeHost(result: .failure(ApplyRefused(code: "declined", reason: "not confirmed")))
    }
    var stopped = FailurePath(
      name: "apply stopped", arguments: apply, status: .applyIncomplete,
      code: "apply_incomplete", text: ["commline: setup apply: step_failed: /p.json: a step failed"]
    )
    stopped.jsonMessage = "/p.json: a step failed"
    stopped.host = { FakeHost(result: .failure(ApplyIncomplete(reason: "a step failed"))) }
    let link = ["setup", "link", "--plan", "/p.json"]
    var refusedLink = FailurePath(
      name: "link refused", arguments: link, status: .applyRefused, code: "apply_refused",
      text: [
        "commline: setup link: target_writable: /p.json: /f: it can be changed; nothing was changed"
      ])
    refusedLink.jsonMessage = "/p.json: /f: it can be changed; nothing was changed"
    refusedLink.host = {
      FakeHost(
        result: .failure(ApplyRefused(code: "target_writable", reason: "/f: it can be changed")))
    }
    let undo = ["setup", "undo", "--plan", "/p.json"]
    var refusedUndo = FailurePath(
      name: "undo refused", arguments: undo, status: .applyRefused, code: "undo_refused",
      text: ["commline: setup undo: declined: /p.json: not confirmed; nothing was changed"])
    refusedUndo.jsonMessage = "/p.json: not confirmed; nothing was changed"
    refusedUndo.host = {
      FakeHost(result: .failure(ApplyRefused(code: "declined", reason: "not confirmed")))
    }
    var stoppedUndo = FailurePath(
      name: "undo stopped", arguments: undo, status: .applyIncomplete, code: "undo_incomplete",
      text: ["commline: setup undo: step_failed: /p.json: cut"])
    stoppedUndo.jsonMessage = "/p.json: cut"
    stoppedUndo.host = { FakeHost(result: .failure(ApplyIncomplete(reason: "cut"))) }
    return [
      refusedAnswers, checks, refusedApply, stopped, refusedLink, refusedUndo, stoppedUndo,
      failed(["install"]), failed(["uninstall"]), failed(["owner", "recover"]),
      failed(["agent", "add"], owner + ["--family", "f", "--role", "agent", "--name", "a"]),
      failed(["family", "migrate"], owner + ["--plan", "/p.json"]), plan,
    ]
  }
}
