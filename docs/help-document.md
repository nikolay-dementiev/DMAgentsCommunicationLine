# The help document

`commline help --json` prints the command catalog as one document, for a program or an agent that wants to know
the commands, their options and the exit statuses without parsing the text help. It is version 1 of the
convention of [json.md](json.md). It is built from the same catalog as the text help, so the two cannot
disagree. Like the text help it connects to nothing, reads no token, makes no host call and exits 0.

## The forms

| Form | `commands` holds |
|---|---|
| `commline help --json`, `commline --help --json` | every command |
| `commline <words> --help --json`, `commline <words> -h --json`, `commline help <words> --json` | the one command the words name |
| the same with words that start several commands (`commline setting --help --json`) | the commands under those words |

`global_options` and `exit_statuses` are always present, in every form. Words that name nothing are a usage
error: the error document of [json.md](json.md) on standard error, nothing on standard output, exit status 2.
Without `--json` the help is the text of [cli.md](cli.md), unchanged.

## The document

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | 1 |
| `program` | string | `commline` |
| `commands` | array | the commands asked for, in the order of the catalog |
| `commands[].words` | array | the words of the command, such as `["setting", "list"]` |
| `commands[].name` | string | the words joined by a space |
| `commands[].summary` | string | what the command does, in one line |
| `commands[].audience` | string | `agent` (any principal), `owner` or `host` (runs on the machine, no service) |
| `commands[].token` | string | the token it needs: `own` (the caller's own principal token), `owner`, `owner_or_observer`, `any` (a principal's, the owner's, the observer's or the starter's) or `none` |
| `commands[].operation` | string or null | the operation of the service it sends, or null for a command that is not one request |
| `commands[].takes_json` | boolean | whether it takes `--json` |
| `commands[].positionals` | array | the positional arguments, in order |
| `commands[].positionals[].name` | string | the name of the argument |
| `commands[].positionals[].summary` | string | what it is |
| `commands[].options` | array | the options of this command, apart from the global ones |
| `commands[].options[].name` | string | the option without its dashes |
| `commands[].options[].takes_value` | boolean | false for a flag |
| `commands[].options[].placeholder` | string or null | what the value stands for; null for a flag |
| `commands[].options[].summary` | string | what it does |
| `commands[].options[].required` | boolean | whether the command refuses a line without it |
| `commands[].options[].repeatable` | boolean | whether it may be given more than once |
| `commands[].exactly_one_of` | array | groups of option names of which exactly one is needed |
| `commands[].at_most_one_of` | array | groups of option names of which at most one may be given |
| `commands[].document` | object or null | the document the command prints under `--json`; null when its success output is not a versioned document |
| `commands[].document.name` | string | the name of the document, in the table below |
| `commands[].document.version` | integer | its version |
| `global_options` | array | the options every service command takes; each has the fields of `commands[].options[]` |
| `global_options[].name` | string | the option without its dashes |
| `global_options[].takes_value` | boolean | false for a flag |
| `global_options[].placeholder` | string or null | what the value stands for |
| `global_options[].summary` | string | what it does |
| `global_options[].required` | boolean | always false |
| `global_options[].repeatable` | boolean | always false |
| `exit_statuses` | array | every exit status, as in [cli.md](cli.md#exit-statuses) |
| `exit_statuses[].code` | integer | the status |
| `exit_statuses[].name` | string | a stable name, such as `not_found` |
| `exit_statuses[].meaning` | string | what it means, for a person |

## The documents the commands print

| Name | Where it is described |
|---|---|
| `send` | [agent documents](agent-documents.md) |
| `inbox` | [agent documents](agent-documents.md) |
| `read` | [agent documents](agent-documents.md) |
| `wait` | [agent documents](agent-documents.md) |
| `whoami` | [the whoami document](agent-documents.md#whoami) |
| `health` | [the health document](health.md) |
| `setting list` | [the settings list document](settings.md#the-settings-list-document) |
| `setting audit` | [the settings audit document](settings.md#the-settings-audit-document) |
| `install` | [host commands](json.md#host-commands) |
| `uninstall` | [host commands](json.md#host-commands) |
| `owner recover` | [host commands](json.md#host-commands) |
| `autostart status` | [the autostart status document](json.md#autostart-status) |
| `autostart log` | [the autostart log document](json.md#autostart-log) |
| `autostart state` | [the autostart state document](json.md#autostart-state) |
| `setup discover` | [the discover document](setup.md#the-discover-document-version-1) |
| `setup apply` | [the apply document](setup.md#the-apply-document-version-1) |
| `setup link` | [the link document](setup.md#the-link-document-version-1) |
| `setup doctor` | [the doctor document](setup.md#the-doctor-document-version-1) |
| `setup undo` | [the undo document](setup.md#the-undo-document-version-1) |
| `setup plan` | [the plan document](setup.md#the-plan-document-version-1) |
| `agent add` | [host commands](json.md#host-commands) |
| `agent check` | [the agent check document](agents.md#the-agent-check-document) |
| `family migrate` | [family migrate](cli.md#family-migrate) |

Every other command prints a plain result of the service, with no `version`, or only `ok`.
