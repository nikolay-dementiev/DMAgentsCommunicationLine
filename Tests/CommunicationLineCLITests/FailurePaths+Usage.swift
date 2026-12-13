extension FailurePath {
  /// Command lines that are wrong. Nothing is sent for any of them.
  static func usage(_ files: FailureFiles) -> [FailurePath] {
    parsing + shapes + values(files)
  }

  private static func wrong(
    _ name: String, _ arguments: [String], _ message: String, see command: String = ""
  ) -> FailurePath {
    let pointer = command.isEmpty ? "commline --help" : "commline \(command) --help"
    return FailurePath(
      name: name, arguments: arguments, status: .usage, code: "usage",
      text: ["commline: \(message)", "commline: see \(pointer)"])
  }

  /// A wrong `agent add`.
  private static func wrongAgent(_ name: String, _ arguments: [String], _ message: String)
    -> FailurePath
  {
    wrong(name, arguments, message, see: "agent add")
  }

  private static var parsing: [FailurePath] {
    [
      wrong("unknown option", ["inbox", "--bogus"], "unknown option --bogus", see: "inbox"),
      wrong("value missing", ["inbox", "--store"], "--store needs a value", see: "inbox"),
      wrong(
        "flag with a value", ["wait", "--until-mail=1"], "--until-mail takes no value", see: "wait"),
      wrong(
        "token as an argument", ["inbox", "--token", "secret"],
        "a token is never taken from an argument: use --token-file <path> or standard input",
        see: "inbox"),
      wrong("no command", [], "no command given"),
      wrong("unknown command", ["frobnicate"], "unknown command frobnicate"),
      wrong(
        "unknown help target", ["help", "nope"], "no command or group of commands named \"nope\""),
      wrong("empty home", ["install", "--home", ""], "--home must not be empty", see: "install"),
    ]
  }

  private static var shapes: [FailurePath] {
    [
      wrong("positional missing", ["read"], "usage: commline read <message-id>", see: "read"),
      wrong(
        "option of another command", ["inbox", "--family", "x"],
        "--family does not apply to inbox; usage: commline inbox [--after <cursor> | --all]",
        see: "inbox"),
      wrong(
        "required option missing", ["send", "--subject", "s", "--body", "b"],
        "--to <principal id> is required: a recipient; repeat it for several", see: "send"),
      wrong(
        "exactly one of two", ["send", "--to", "p", "--subject", "s"],
        "give exactly one of --body, --body-file", see: "send"),
      wrong(
        "neither store nor socket", ["inbox"],
        "give exactly one of --store <folder> and --socket <path>", see: "inbox"),
      wrong(
        "store and socket", ["inbox", "--store", "/s", "--socket", "/x"],
        "give exactly one of --store <folder> and --socket <path>", see: "inbox"),
    ]
  }

  private static func values(_ files: FailureFiles) -> [FailurePath] {
    let store = ["--store", "/s"]
    let send = ["send", "--to", "p", "--subject", "s", "--body-file"]
    let agent = ["agent", "add", "--store", "/s", "--family", "f"]
    return [
      wrong(
        "cursor not a number", ["inbox", "--after", "x"] + store,
        "--after must be a whole number of at least 0", see: "inbox"),
      wrong(
        "limit too small", ["activity", "--limit", "0"] + store,
        "--limit must be a whole number of at least 1", see: "activity"),
      wrong(
        "timeout not a number", ["wait", "--timeout", "x"] + store,
        "--timeout must be a whole number of at least 0", see: "wait"),
      wrong(
        "grant id not a number", ["grant", "revoke", "x"] + store,
        "grant-id must be a whole number of at least 0", see: "grant revoke"),
      wrong(
        "body file unreadable", send + [files.missing] + store,
        "cannot read the body file \(files.missing)", see: "send"),
      wrong(
        "body file not text", send + [files.binaryBody] + store,
        "the body file \(files.binaryBody) is not UTF-8 text", see: "send"),
      wrong(
        "waiter with a time limit", ["wait", "--until-mail", "--timeout", "1"] + store,
        "--until-mail has no time limit, so it takes no --timeout", see: "wait"),
      wrongAgent(
        "agent role", agent + ["--role", "a`b", "--name", "a"],
        "--role must not contain control, format or line separator characters, backticks, @ or $ (found `)"
      ),
      wrongAgent(
        "agent client", agent + ["--role", "agent", "--name", "a", "--client", "x"],
        "--client must be claude-code"),
      wrongAgent(
        "agent name", agent + ["--role", "agent", "--name", "a`b"],
        "--name must not contain control, format or line separator characters, backticks, @ or $ (found `)"
      ),
      wrongAgent(
        "agent role at", agent + ["--role", "a@b", "--name", "a"],
        "--role must not contain control, format or line separator characters, backticks, @ or $ (found @)"
      ),
      wrongAgent(
        "agent name dollar", agent + ["--role", "agent", "--name", "a$b"],
        "--name must not contain control, format or line separator characters, backticks, @ or $ (found $)"
      ),
      wrongAgent(
        "agent name at", agent + ["--name", "@a"],
        "--name must not contain control, format or line separator characters, backticks, @ or $ (found @)"
      ),
    ]
  }
}
