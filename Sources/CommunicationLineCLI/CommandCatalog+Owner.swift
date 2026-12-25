import CommunicationLineWire
import Foundation

extension CommandCatalog {
  private static let tokenOut = OptionSpec.value(
    "token-out", "path", "the file the new token is written to; it is never printed",
    required: true)
  private static let familyFilter = OptionSpec.value(
    "family", "name", "only this family")

  static let ownerCommands: [Command] = [
    Command(
      spec: .service(
        ["owner", "init"], .owner, "create the owner token, once, when the store is new",
        options: [tokenOut], token: .none),
      operation: "owner.credential", needsToken: false, presentation: .token,
      arguments: { _, _ in [:] }),
    Command(
      spec: .service(
        ["owner", "rotate"], .owner, "replace the owner token with a new one", options: [tokenOut]),
      operation: "owner.credential", needsToken: true, presentation: .token,
      arguments: { _, _ in [:] }),
    Command(
      spec: .service(
        ["principal", "create"], .owner, "create a principal",
        options: [
          .value("family", "name", "the family it belongs to", required: true),
          .value("role", "label", "a free label; it gives no right"),
          .value("name", "name", "its name", required: true),
        ]),
      operation: "principal.create", needsToken: true, presentation: .principal,
      arguments: { invocation, _ in
        var arguments: [String: WireValue] = [
          "family": .string(try required(invocation, "family")),
          "name": .string(try required(invocation, "name")),
        ]
        arguments["role"] = invocation.single("role").map { .string($0) }
        return arguments
      }),
    Command(
      spec: .service(
        ["principal", "list"], .owner, "list the principals", options: [familyFilter],
        token: .observerAccepted),
      operation: "principal.list", needsToken: true, presentation: .principals,
      arguments: { invocation, _ in
        invocation.single("family").map { ["family": .string($0)] } ?? [:]
      }),
    Command(
      spec: .service(
        ["activity"], .owner, "list the activity records",
        options: [
          .value("after", "cursor", "list only the records after this cursor"),
          .value("limit", "n", "at most this many records"),
        ]),
      operation: "activity.list", needsToken: true, presentation: .activity,
      arguments: { invocation, _ in
        var arguments: [String: WireValue] = [:]
        if let after = invocation.single("after") {
          arguments["after"] = .integer(try integer(after, "--after"))
        }
        if let limit = invocation.single("limit") {
          arguments["limit"] = .integer(try integer(limit, "--limit", minimum: 1))
        }
        return arguments
      }),
    Command(
      spec: .service(
        ["health"], .owner, "show the health of the service: pending mail and who is listening",
        options: [familyFilter], token: .observerAccepted),
      operation: "health", needsToken: true, presentation: .health,
      arguments: { invocation, _ in
        invocation.single("family").map { ["family": .string($0)] } ?? [:]
      }),
    Command(
      spec: .service(["health", "cleanup"], .owner, "run the cleanup now"),
      operation: "health.cleanup", needsToken: true, presentation: .cleanup,
      arguments: { _, _ in [:] }),
    principalCommand("disable", "disable a principal; its token stops working"),
    principalCommand("enable", "enable a principal again"),
    Command(
      spec: .service(
        ["credential", "issue"], .owner, "issue a new token for a principal",
        positionals: [.named("principal-id", "the principal that gets the token")],
        options: [tokenOut]),
      operation: "credential.issue", needsToken: true, presentation: .token,
      arguments: { _, positionals in ["principal": .string(positionals[0])] }),
    Command(
      spec: .service(
        ["observer", "issue"], .owner,
        "issue the read-only observer token; it replaces the one issued before", options: [tokenOut]
      ),
      operation: "observer.issue", needsToken: true, presentation: .token,
      arguments: { _, _ in [:] }),
    Command(
      spec: .service(["observer", "revoke"], .owner, "revoke the observer token"),
      operation: "observer.revoke", needsToken: true, presentation: .acknowledged,
      arguments: { _, _ in [:] }),
    Command(
      spec: .service(
        ["starter", "issue"], .owner,
        "issue the token of the program that starts agents; it replaces the one issued before",
        options: [tokenOut]),
      operation: "starter.issue", needsToken: true, presentation: .token,
      arguments: { _, _ in [:] }),
    Command(
      spec: .service(["starter", "revoke"], .owner, "revoke the starter token"),
      operation: "starter.revoke", needsToken: true, presentation: .acknowledged,
      arguments: { _, _ in [:] }),
    Command(
      spec: .service(
        ["autostart", "allow"], .owner, "allow an agent to be started by the letters of a source",
        options: [
          .value("agent", "principal id", "the agent that may be started", required: true),
          .value("from-principal", "principal id", "the letters of this principal count"),
          .value("from-family", "name", "the letters of this family count"),
        ],
        exactlyOneOf: [["from-principal", "from-family"]]),
      operation: "start_rule.add", needsToken: true, presentation: .grantID,
      arguments: { invocation, _ in
        let agent = try required(invocation, "agent")
        var arguments: [String: WireValue] = ["agent": .string(agent), "kind": .string("wake")]
        if let principal = invocation.single("from-principal") {
          arguments["source_principal"] = .string(principal)
        }
        if let family = invocation.single("from-family") {
          arguments["source_family"] = .string(family)
        }
        return arguments
      }),
    Command(
      spec: .service(
        ["autostart", "disallow"], .owner, "revoke a right to start",
        positionals: [.named("rule-id", "the rule to revoke")]),
      operation: "start_rule.remove", needsToken: true, presentation: .acknowledged,
      arguments: { _, positionals in ["id": .integer(try integer(positionals[0], "rule-id"))] }),
    Command(
      spec: .service(
        ["autostart", "rights"], .owner, "list the rights to start",
        options: [.value("agent", "principal id", "only the rights of this agent")]),
      operation: "start_rule.list", needsToken: true, presentation: .startRules,
      arguments: { invocation, _ in
        invocation.single("agent").map { ["agent": .string($0)] } ?? [:]
      }),
    Command(
      spec: .service(
        ["rule", "add"], .owner, "allow mail from one family to another",
        positionals: [
          .named("from-family", "the sending family"), .named("to-family", "the receiving family"),
        ]),
      operation: "rule.add", needsToken: true, presentation: .acknowledged,
      arguments: { _, positionals in
        ["from": .string(positionals[0]), "to": .string(positionals[1])]
      }),
    Command(
      spec: .service(
        ["rule", "remove"], .owner, "stop allowing mail from one family to another",
        positionals: [
          .named("from-family", "the sending family"), .named("to-family", "the receiving family"),
        ]),
      operation: "rule.remove", needsToken: true, presentation: .acknowledged,
      arguments: { _, positionals in
        ["from": .string(positionals[0]), "to": .string(positionals[1])]
      }),
    Command(
      spec: .service(
        ["rule", "list"], .owner, "list the rules between families", options: [familyFilter]),
      operation: "rule.list", needsToken: true, presentation: .rules,
      arguments: { invocation, _ in
        invocation.single("family").map { ["family": .string($0)] } ?? [:]
      }),
    Command(
      spec: .service(
        ["grant", "add"], .owner, "let a reader see the mail of a target",
        options: [
          .value("reader-principal", "principal id", "the reader is this principal"),
          .value("reader-family", "name", "the reader is every principal of this family"),
          .value("target-principal", "principal id", "the target is this principal"),
          .value("target-family", "name", "the target is this family"),
          .flag("target-global", "the target is every principal"),
          .value(
            "expires-at-ms", "milliseconds",
            "the grant ends at this time, in milliseconds since 1970-01-01 UTC"),
        ],
        exactlyOneOf: [
          ["reader-principal", "reader-family"],
          ["target-principal", "target-family", "target-global"],
        ]),
      operation: "grant.add", needsToken: true, presentation: .grantID, arguments: grantArguments),
    Command(
      spec: .service(
        ["grant", "revoke"], .owner, "revoke a grant",
        positionals: [.named("grant-id", "the grant to revoke")]),
      operation: "grant.revoke", needsToken: true, presentation: .acknowledged,
      arguments: { _, positionals in ["id": .integer(try integer(positionals[0], "grant-id"))] }),
    Command(
      spec: .service(["grant", "list"], .owner, "list the grants"),
      operation: "grant.list", needsToken: true, presentation: .grants,
      arguments: { _, _ in [:] }),
    Command(
      spec: .service(
        ["setting", "get"], .agent, "show the value of a setting",
        positionals: [.named("key", "the setting")]),
      operation: "setting.get", needsToken: true, presentation: .setting,
      arguments: { _, positionals in ["key": .string(positionals[0])] }),
    Command(
      spec: .service(["setting", "list"], .agent, "list every setting that applies to the caller"),
      operation: "setting.list", needsToken: true, presentation: .settingList,
      arguments: { _, _ in [:] }),
    Command(
      spec: .service(
        ["setting", "audit"], .owner, "list the changes made to settings",
        options: [
          .value("key", "setting", "list only the changes of this setting"),
          .value("after", "cursor", "list only the records after this cursor"),
          .value("limit", "n", "at most this many records per page"),
          .flag("all", "follow the cursor and list every record, not one page"),
        ], atMostOneOf: [["after", "all"]]),
      operation: "setting.audit", needsToken: true, presentation: .settingAudit,
      arguments: { invocation, _ in
        if invocation.flags.contains("all") && invocation.has("after") {
          throw UsageError("--all cannot be combined with --after: it starts at the beginning")
        }
        var arguments: [String: WireValue] = [:]
        if let key = invocation.single("key") { arguments["key"] = .string(key) }
        if let after = invocation.single("after") {
          arguments["after"] = .integer(try integer(after, "--after"))
        }
        if let limit = invocation.single("limit") {
          arguments["limit"] = .integer(try integer(limit, "--limit", minimum: 1))
        }
        return arguments
      }),
    Command(
      spec: .service(
        ["setting", "set"], .owner, "change a setting",
        positionals: [
          .named("key", "the setting"),
          .named("value", "an integer, true or false, or text"),
        ],
        options: [
          .value("scope", "global|family|principal", "where the value applies"),
          .value("subject", "name", "the family or principal the scope names"),
        ]),
      operation: "setting.set", needsToken: true, presentation: .acknowledged,
      arguments: settingArguments),
  ]

  private static func principalCommand(_ verb: String, _ summary: String) -> Command {
    Command(
      spec: .service(
        ["principal", verb], .owner, summary,
        positionals: [.named("principal-id", "the principal")]),
      operation: "principal.\(verb)", needsToken: true, presentation: .acknowledged,
      arguments: { _, positionals in ["principal": .string(positionals[0])] })
  }

  private static func grantArguments(_ invocation: Invocation, _: [String]) throws
    -> [String: WireValue]
  {
    let reader = chosen(invocation, ["reader-principal", "reader-family"])
    let target = chosen(invocation, ["target-principal", "target-family", "target-global"])
    var arguments: [String: WireValue] = [
      "reader_kind": .string(reader == "reader-family" ? "family" : "principal"),
      "reader": .string(try required(invocation, reader)),
    ]
    switch target {
    case "target-global": arguments["target_kind"] = .string("global")
    case "target-family":
      arguments["target_kind"] = .string("family")
      arguments["target"] = .string(try required(invocation, target))
    default:
      arguments["target_kind"] = .string("principal")
      arguments["target"] = .string(try required(invocation, target))
    }
    if let expiry = invocation.single("expires-at-ms") {
      arguments["expires_at_ms"] = .integer(try integer(expiry, "--expires-at-ms"))
    }
    return arguments
  }

  private static func settingArguments(_ invocation: Invocation, _ positionals: [String]) throws
    -> [String: WireValue]
  {
    var arguments: [String: WireValue] = ["key": .string(positionals[0])]
    let text = positionals[1]
    if let number = Int64(text) {
      arguments["value"] = .integer(number)
    } else if text == "true" || text == "false" {
      arguments["value"] = .bool(text == "true")
    } else {
      arguments["value"] = .string(text)
    }
    if let scope = invocation.single("scope") { arguments["scope"] = .string(scope) }
    if let subject = invocation.single("subject") { arguments["subject"] = .string(subject) }
    return arguments
  }
}
