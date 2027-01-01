extension CommandSpecs {
  private static let home = OptionSpec.value(
    "home", "folder", "the home folder to use, instead of the one of the caller")

  private static let store = OptionSpec.value(
    "store", "folder", "the store folder; the files of the new principals go inside it",
    required: true)

  private static let ownerTokenFile = OptionSpec.value(
    "token-file", "path",
    "the file that holds the owner token; without it the token is read from standard input")

  private static let agentStore = OptionSpec.value(
    "store", "folder", "the store folder; the agent's files are inside it", required: true)

  private static let agentTokenFile = OptionSpec.value(
    "token-file", "path",
    "the file that holds the agent's own token; without it the token is read from standard input")

  private static let jsonFlag = OptionSpec.flag("json", "print the result as one JSON object")

  private static let autostartToken = OptionSpec.value(
    "token-file", "path",
    "the file that holds the token; without it the owner token file of the store is read")

  private static let autostartOptions: [OptionSpec] = [
    .value("store", "folder", "the store folder, instead of the installed one"),
    autostartToken, home,
  ]

  /// The commands that run on the machine without the service.
  static let hostSpecs: [CommandSpec] = [
    .local(
      ["install"], .host, "install the service and the commands, and start the service",
      options: [home, .flag("mail-only", "place only the mail programs"), jsonFlag]),
    .local(
      ["uninstall"], .host,
      "remove what install wrote; the store stays unless --delete-data is given",
      options: [
        home, .flag("delete-data", "also delete the store, when no mail is pending"), jsonFlag,
      ]),
    .local(
      ["mail-wake", "enable"], .host,
      "start mail-wake now and at every login; it tells the person about mail nobody is reading",
      options: [home]),
    .local(
      ["mail-wake", "disable"], .host,
      "stop mail-wake and remove its login item",
      options: [home]),
    .local(
      ["owner", "recover"], .host,
      "give the owner a new token when the token file is lost; the service is stopped meanwhile",
      options: [home, jsonFlag]),
    .local(
      ["autostart", "enable"], .owner,
      "switch waking on for one agent; asks you on a terminal",
      options: [
        .value("agent", "family/name or id", "the agent to wake", required: true),
        .value(
          "from-family", "name", "a further family whose letters wake it", repeatable: true),
        .value(
          "from-principal", "family/name or id", "a further agent whose letters wake it",
          repeatable: true),
        autostartToken, home,
      ]),
    .local(
      ["autostart", "disable"], .owner, "switch waking off and take back what enable made",
      options: [
        .value("agent", "family/name or id", "the agent to switch off"),
        .flag("all", "switch every agent off"), autostartToken, home,
      ],
      atMostOneOf: [["agent", "all"]]),
    .local(
      ["autostart", "state"], .host,
      "what the program that wakes says now, for other programs; no service, no token",
      options: [
        .value("store", "folder", "the store folder; without it the installed one"), home,
        .flag("json", "print one JSON document"),
      ]),
    .local(
      ["autostart", "stop"], .host,
      "stop all starts of agents at once; needs neither the service nor a token",
      options: autostartOptions),
    .local(
      ["autostart", "resume"], .owner, "let agents be started again after a stop",
      options: autostartOptions),
    .local(
      ["autostart", "status"], .owner, "say whether starts are stopped and how many are open",
      options: autostartOptions + [jsonFlag]),
    .local(
      ["autostart", "log"], .owner, "say per agent what was started, with an estimate of it",
      options: autostartOptions + [jsonFlag]),
    .local(
      ["setup", "discover"], .host,
      "say what is already set up on this machine; read-only",
      options: [
        home,
        .value(
          "projects", "folder", "a folder of projects to look through", repeatable: true),
        .value("mailbox", "file", "a mailbox file to look at", repeatable: true),
        jsonFlag,
      ]),
    .local(
      ["setup", "plan"], .host,
      "turn an answers file into a plan of what would be set up; changes nothing but the plan file",
      options: [
        .value("answers", "file", "the answers file", required: true),
        .value("out", "file", "where the plan is written; it must not exist", required: true),
        ownerTokenFile, home, jsonFlag,
      ]),
    .local(
      ["setup", "apply"], .host,
      "run a plan in your terminal after one question; changes only what the screen lists",
      options: [
        .value("plan", "file", "the plan file of setup plan", required: true),
        ownerTokenFile, home, jsonFlag,
      ]),
    .local(
      ["setup", "link"], .host,
      "add the mail section to the instruction files of an applied plan after one question in "
        + "your terminal; changes only what the screen lists",
      options: [
        .value("plan", "file", "the plan file of setup plan", required: true),
        .flag("print", "write nothing; print each section and the file it goes to"),
        home, jsonFlag,
      ]),
    .local(
      ["setup", "undo"], .host,
      "take back what setup apply and link made of one plan, after one question in your terminal; "
        + "keeps the mail database, all mail and what someone else uses",
      options: [
        .value("plan", "file", "the plan file that was applied"),
        .value("journal", "file", "or the record of the run; with neither, the one there is"),
        .flag("dry-run", "print what would be done, ask nothing and change nothing"),
        ownerTokenFile, home, jsonFlag,
      ], atMostOneOf: [["plan", "journal"]]),
    .local(
      ["setup", "doctor"], .host,
      "say whether mail reaches every agent setup made, and what to run for each problem; changes "
        + "nothing",
      options: [
        .flag("round-trip", "send one test message to each agent, after one question"),
        ownerTokenFile, home, jsonFlag,
      ]),
    .local(
      ["agent", "add"], .owner,
      "create an agent with its token file, instruction file and mail command",
      options: [
        store, ownerTokenFile,
        .value("family", "name", "the family of the agent", required: true),
        .value("role", "label", "a free label; it gives no right"),
        .value("name", "name", "its name", required: true),
        .value("client", "claude-code", "also write the mail command of this client"),
        home, jsonFlag,
      ]),
    .local(
      ["agent", "check"], .agent,
      "compare the instruction file and the mail command of this agent with the current templates; "
        + "read-only, exit 12 when a file differs, is missing or cannot be read",
      options: [
        agentStore, agentTokenFile,
        .value("client", "claude-code", "also check the mail command of this client"),
        home, jsonFlag,
      ]),
    .local(
      ["family", "migrate"], .owner,
      "create the agents of a family from a plan file and prove that mail flows between them",
      options: [
        store, ownerTokenFile,
        .value(
          "plan", "file", "the plan file: one family and its agents", required: true),
        .flag("dry-run", "check everything and print what would be created, creating nothing"),
        .flag("json", "print the report as one JSON object"),
        home,
      ], atMostOneOf: [["dry-run", "json"]]),
  ]
}
