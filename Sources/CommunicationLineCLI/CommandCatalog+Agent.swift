import CommunicationLineWire
import Foundation

extension CommandCatalog {
  static let agentCommands: [Command] = [
    Command(
      spec: .service(
        ["send"], .agent, "send a message to one or more principals",
        options: [
          .value(
            "to", "principal id", "a recipient; repeat it for several", required: true,
            repeatable: true),
          .value("subject", "text", "the subject line", required: true),
          .value("body", "text", "the body, given on the command line"),
          .value("body-file", "path", "the body, read from a UTF-8 text file"),
          .value(
            "mail-id", "uuid",
            "the name you give the message, a UUID; a second send with the same one is refused"),
        ], exactlyOneOf: [["body", "body-file"]]),
      operation: "send", needsToken: true, presentation: .messageID,
      arguments: { invocation, _ in
        let source = chosen(invocation, ["body", "body-file"])
        let body: String
        if source == "body" {
          body = try required(invocation, "body")
        } else {
          let path = try required(invocation, "body-file")
          guard let data = FileManager.default.contents(atPath: path) else {
            throw UsageError("cannot read the body file \(path)")
          }
          // Not `String(data:encoding:)`: it drops a leading byte order mark, and a body is kept byte for byte.
          guard let text = String(validating: data, as: UTF8.self) else {
            throw UsageError("the body file \(path) is not UTF-8 text")
          }
          body = text
        }
        var arguments: [String: WireValue] = [
          "to": .array(invocation.all("to").map { .string($0) }),
          "subject": .string(try required(invocation, "subject")), "body": .string(body),
        ]
        if let mailID = invocation.single("mail-id") { arguments["mail_id"] = .string(mailID) }
        return arguments
      }),
    Command(
      spec: .service(
        ["inbox"], .agent, "list the messages waiting for the caller",
        options: [
          .value("after", "cursor", "list only the entries after this cursor"),
          .flag("all", "follow the cursor and list every entry, not one page"),
        ], atMostOneOf: [["after", "all"]]),
      operation: "inbox", needsToken: true, presentation: .inbox,
      arguments: { invocation, _ in
        if invocation.flags.contains("all") && invocation.has("after") {
          throw UsageError("--all cannot be combined with --after: it starts at the beginning")
        }
        guard let after = invocation.single("after") else { return [:] }
        return ["after": .integer(try integer(after, "--after"))]
      }),
    Command(
      spec: .service(
        ["whoami"], .agent, "show who the token belongs to, what it may do and what waits for it",
        token: .anyToken),
      operation: "whoami", needsToken: true, presentation: .caller,
      arguments: { _, _ in [:] }),
    Command(
      spec: .service(
        ["read"], .agent, "show one message",
        positionals: [.named("message-id", "the message to show")]),
      operation: "read", needsToken: true, presentation: .message,
      arguments: { _, positionals in ["id": .string(positionals[0])] }),
    Command(
      spec: .service(
        ["acknowledge"], .agent, "mark a message as handled",
        positionals: [.named("message-id", "the message to acknowledge")]),
      operation: "acknowledge", needsToken: true, presentation: .acknowledged,
      arguments: { _, positionals in ["id": .string(positionals[0])] }),
    Command(
      spec: .service(
        ["wait"], .agent, "wait until mail arrives",
        options: [
          .value("timeout", "seconds", "give up after this many seconds"),
          .flag(
            "until-mail", "wait without a time limit and keep trying while the service is away"),
        ], atMostOneOf: [["timeout", "until-mail"]]),
      operation: "wait", needsToken: true, presentation: .outcome,
      arguments: { invocation, _ in
        var arguments: [String: WireValue] = [:]
        guard let timeout = invocation.single("timeout") else { return arguments }
        if invocation.flags.contains("until-mail") {
          throw UsageError("--until-mail has no time limit, so it takes no --timeout")
        }
        arguments["timeout"] = .integer(try integer(timeout, "--timeout"))
        return arguments
      }),
    Command(
      spec: .service(
        ["events"], .agent,
        "print what changed in the mail the caller may read, one JSON line per event",
        options: [
          .value("after", "position", "print only the events after this position; 0 is the start"),
          .flag("follow", "keep running and print each event as it happens"),
        ]),
      operation: "events", needsToken: true, presentation: .eventStream,
      arguments: { invocation, _ in
        guard invocation.flags.contains("json") else {
          throw UsageError("events prints JSON lines only: add --json")
        }
        let after = try invocation.single("after").map { try integer($0, "--after", minimum: 0) }
        return ["after": .integer(after ?? 0)]
      }),
    Command(
      spec: .service(
        ["presence", "report"], .agent, "say what the client session of the agent is doing",
        options: [
          .value("client", "name", "the client, of a-z, 0-9 and hyphen", required: true),
          .value(
            "coverage", "wakes|turn_end|none", "how the client can be shown mail", required: true),
          .value("session-id", "text", "the id of the session in the client", required: true),
          .value("state", "open|ended", "whether the session runs", required: true),
          .value("turn", "busy|idle", "whether a turn is running", required: true),
          .value(
            "client-pid", "pid", "the process of the session; required for an open session"),
          .value("end", "finished|interrupted|failed", "how the last turn ended"),
          .value("background", "none|some|unknown", "whether something runs behind the session"),
          .value("permissions", "asked|skipped|unknown", "whether the client asks for them"),
        ]),
      operation: "presence.report", needsToken: true, presentation: .acknowledged,
      arguments: { invocation, _ in
        _ = try SessionFacts(invocation)
        var arguments: [String: WireValue] = [
          "client": .string(try required(invocation, "client")),
          "coverage": .string(try required(invocation, "coverage")),
          "session_id": .string(try required(invocation, "session-id")),
          "state": .string(try required(invocation, "state")),
          "turn": .string(try required(invocation, "turn")),
        ]
        if let pid = invocation.single("client-pid") {
          arguments["client_pid"] = .integer(try integer(pid, "--client-pid", minimum: 1))
        }
        return arguments
      }),
  ]
}
