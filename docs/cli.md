# The `commline` command

Status: settled as of the v0.2 release. The name is a working name.

```
commline (--store <folder> | --socket <path>) [--token-file <path>] [--json] <command> [options]
```

`--store` names the store folder of a running [service](service.md); the socket is `commline.sock` in it.
`--socket` names the socket directly. Exactly one of them is required.

## The token

A token is read from the file named by `--token-file`, or, without that option, from the first line of
standard input. It is **never** taken from an argument or from the environment, where other processes
could read it. `--token <value>` and `--token=<value>` are a usage error and nothing is sent.
`--token-file` given twice is a usage error too, so that a later one can never replace the first.

A token file must be a regular file (not a link) owned by the caller, and must not be readable or
writable by group or others (mode 0600). Otherwise the command stops before it connects, with status 10.

`owner init` is the only command that asks the service without a token. The host commands `install`, `uninstall` and
`owner recover` read none either; `agent add` and `family migrate` read the owner token. `autostart stop` needs none.
`autostart stop`, `resume`, `status` and `log` read a token from `--token-file` or else from the owner token file of the
store, never from standard input.

### Commands that issue a token

`owner init`, `owner rotate`, `credential issue`, `observer issue` and `starter issue` never print the token. A token on standard output
ends up in a terminal scrollback, a shell history of a pipe, or a log. These commands require
`--token-out <path>`: without it the command is a usage error (status 2) and nothing is sent. The
program creates the file itself before it asks the service, with mode 0600, exclusively
(`O_EXCL`) and without following a symbolic link, so an existing file or a link is refused and left
as it is. It writes the token and a newline after the service has answered, and removes the file
when the service fails or answers without a token. Standard output carries only the path:
`token file: <path>`, or `{"token_file":"<path>"}` with `--json`.

## Commands

| Command | Token | Options and arguments |
|---|---|---|
| `owner init` | none | `--token-out <path>` (required). Issues the first owner credential and writes the token to that file |
| `owner rotate` | owner | `--token-out <path>` (required). Replaces the owner credential and writes the new token to that file |
| `principal create` | owner | `--family`, `--name` and optionally `--role <label>`, a free label that gives no right. Prints `id`, `family`, `role` (empty without one), `name` |
| `principal list` | owner | `--family <name>`. One line per principal, see [Principal list](#principal-list) |
| `principal disable <id>`, `principal enable <id>` | owner | |
| `credential issue <principal-id>` | owner | `--token-out <path>` (required). Writes the new token (shown once) to that file |
| `rule add <from> <to>`, `rule remove <from> <to>` | owner | Family names |
| `rule list` | owner | `--family <name>` keeps only the rules that send from that family or into it. Prints one `from`, `to` line per rule (tab separated) |
| `grant add` | owner | `--reader-principal <id>` or `--reader-family <name>`; `--target-principal <id>`, `--target-family <name>` or `--target-global`; `--expires-at-ms <n>`. Prints the grant id |
| `grant revoke <id>`, `grant list` | owner | |
| `activity` | owner | `--after <cursor>`, `--limit <n>`. Prints one `id`, `at_ms`, `actor`, `operation`, `outcome`, `targets` (comma separated) line per record (tab separated) and `next: <cursor>` when more follow |
| `health` | owner | `--family <name>` keeps `pending`, `overdue` and the not-listening count to the recipients of that family. Prints the health report as text, or as the result document with `--json`. Works without any agent session |
| `health cleanup` | owner | Runs cleanup now. Prints `deliveries: <n>`, `messages: <n>` and `activity: <n>`: what it deleted |
| `setting get <key>` | any | Prints the value that applies to the caller |
| `setting list` | any | no option. Prints one line per catalog key: `key`, the value that applies to the caller, its `source` (`principal`, `family`, `global` or `default`), `type` and `unit` (tab separated; the unit is empty when the key has none). The owner also gets one `stored`, `key`, `scope`, `subject`, `value` line per stored value of any scope (the subject is empty for `global`); a principal never sees a value stored for another family or principal. The observer is refused (`owner_required`, exit 5), as for `setting get`. With `--json` it prints the [settings list document](settings.md#the-settings-list-document) |
| `setting audit` | owner | `--key <setting>` keeps the changes of one setting, `--after <cursor>`, `--limit <n>`, or `--all` (not with `--after`). Prints one `id`, `at_ms`, `actor`, `key`, `scope`, `subject`, `old_value`, `new_value` line per change, oldest first (tab separated; empty for a null) and `next: <cursor>` when more follow. With `--all` it asks page after page until none follows, `--limit` being the size of each page, and prints every record once with no `next:` line; nothing is printed if a page fails. It ends with status 8 (`invalid_response`) when the cursor does not advance: it equals the one just sent or is lower, or a page has no records and still has `next`. An unknown `--key` is refused with `unknown_key` (exit 6). With `--json` it prints the [settings audit document](settings.md#the-settings-audit-document); with `--all --json` every record and `"next": null` |
| `setting set <key> <value>` | owner | `--scope global\|family\|principal`, `--subject <name>`. The value is an integer, `true`/`false`, or text |
| `send` | any | `--to <id>` (repeatable), `--subject`, and `--body <text>` or `--body-file <path>`; optional `--mail-id <uuid>`, the name you give the message (see [the Mail-Id](agent-documents.md#the-mail-id)). Without it the Mail-Id is the message id, and the command makes none up. Prints the message id. With `--mail-id` the answer must carry the same Mail-Id in lower case; if it does not, the service is older than this `commline`, the message was stored without it, and the command exits 8 and names the id it was stored under. It never sends again, and a caller must not repeat the send after exit 8 either, because the message was stored |
| `inbox` | any | `--after <cursor>`, or `--all` (not both). Prints one `id`, `sender`, `created_at_ms`, `subject`, `mail_id` line per message (tab separated; control characters in the subject are escaped, so the line has five columns) and `next: <cursor>` when more follow. With `--all` it asks page after page until none follows and prints every entry once, with no `next:` line; nothing is printed if a page fails. It ends with status 8 (`invalid_response`) when the cursor does not advance: it equals the one just sent or is lower, or a page has no entries and still has `next`. With `--all --json` it prints the inbox document with every entry and `"next": null` |
| `whoami` | any token | no option. Prints who the token belongs to, what it may do and what waits for it: `kind:` (`principal`, `owner`, `observer` or `starter`), then for a principal `id:`, `family:`, `role:`, `name:`, `listening:` (`since <ms>` or `no`) and `pending:`, then `operations:` (the operations the kind may call), and for a principal `send to:` (the families it may send to, its own included) and one `read grant:` line per live read grant. The owner, the observer and the starter print only `kind:` and `operations:`. With `--json` it prints the [whoami document](agent-documents.md#whoami) |
| `read <message-id>` | any | Prints `From:`, `To:`, `Subject:`, `Mail-Id:`, an empty line and the body. Does not acknowledge |
| `acknowledge <message-id>` | any | |
| `agent add` | owner | `--store`, `--token-file <path>` (the owner token; without it, standard input), `--family`, `--name`, optionally `--role <label>`, `--client claude-code`, `--home` (not empty), `--json`. Prints the principal id and the files written, or with `--json` the [document](json.md#host-commands) |
| `agent check` | any token | `--store`, `--token-file <path>` (the agent's own token; without it, standard input), `--client claude-code`, `--home` (not empty), `--json`. Compares the instruction file and the mail command of that agent with what the current templates produce, and prints `same`, `differs` (with the line), `missing` or `unreadable` for each. Read-only. Exits 12 when a file is not `same`, with the report on standard output. See [agents](agents.md#checking-the-files-agent-check) |
| `family migrate` | owner | `--store`, `--token-file <path>` (the owner token; without it, standard input), `--plan <file>`, `--dry-run` or `--json`, `--home` (not empty). Creates the agents of a plan and proves their mail, see [Family migrate](#family-migrate) |
| `observer issue` | owner | `--token-out <path>`. Issues the read-only observer token, which can call `health`, `principal list` and `start.list` only; replaces the one issued before |
| `observer revoke` | owner | Revokes the observer token. Succeeds when none exists |
| `starter issue` | owner | `--token-out <path>`. Issues the token of the program that [wakes sessions](waking.md), which `autostart enable` does itself; it can call `whoami`, `start.list`, `start.waiting`, `start.reserve` and `start.report` only and replaces the one issued before |
| `starter revoke` | owner | Revokes the starter token. Succeeds when none exists |
| `autostart allow` | owner | `--agent <principal id>` and one of `--from-principal <principal id>`, `--from-family <name>`. Says that letters of that source may be a reason to [wake](waking.md) the agent, and prints the id of the rule. It wakes nobody unless the agent is switched on with `autostart enable`. Allowing what is already allowed prints the id of the rule that is there. A rule that names a disabled principal is refused |
| `autostart disallow <rule-id>` | owner | Revokes a rule |
| `autostart rights` | owner | `--agent <principal id>` optional. One line for each rule, revoked ones too: id, agent, source, kind, when revoked |
| `events` | any | `--json` (required), `--after <position>`, `--follow`. Prints one JSON line per event of the mail the caller may read, then `caught_up`; with `--follow` it keeps printing. See [events](events.md) |
| `wait` | any | `--timeout <seconds>`. Prints `mail` or `timeout`. |
| `presence report` | any | `--client`, `--coverage wakes\|turn_end\|none`, `--session-id`, `--state open\|ended`, `--turn busy\|idle`, `--client-pid <pid>` (required when `open`), `--end finished\|interrupted\|failed`, `--background none\|some\|unknown`, `--permissions asked\|skipped\|unknown`. Stores what the client session of the token's agent is doing, for `reach` in [health](health.md#reach). Prints `ok`, or with `--json` an empty object. The last three options are not sent to the service: with `--store`, and only for an agent that a person switched on, the command keeps them in a private file of the session under `<store>/start/sessions/`, with the address in `CLAUDE_CODE_MESSAGING_SOCKET`. A file that cannot be written is said on standard error and changes neither the report nor the exit status |
| `wait --until-mail` | any | No time limit: repeats the cycles and reconnects after a service restart. Prints `mail` (with `--json`, the `wait` document) and exits 0 only when mail is pending. Not combinable with `--timeout`. It gives up after ten answers in a row that are neither mail nor a timeout, with exit status 8 |

## Host commands

These act on the machine, not on the service, and need no `--store`, `--socket` or token option:

| Command | Options | What it does |
|---|---|---|
| `install` | `--home <folder>` (not empty), `--mail-only`, `--json` | Installs the service and the mail programs for the caller; with `--mail-only` the mail programs only. See [install](install.md) |
| `uninstall` | `--home <folder>` (not empty), `--delete-data`, `--json` | Removes what the install wrote and the `start` folder of the store; keeps the rest of the store unless `--delete-data` and no mail is pending |
| `mail-wake enable` | `--home <folder>` (not empty) | Starts the login item of `mail-wake` for the caller, now and at every login. `install` places the program and never starts it. See [wake](agent-mail/wake.md) |
| `mail-wake disable` | `--home <folder>` (not empty) | Stops `mail-wake` and removes its login item; `uninstall` does this first and refuses to go on when it fails |
| `autostart enable` | `--agent <family/name or id>` (required), `--from-family <name>` (repeatable), `--from-principal <family/name or id>` (repeatable), `--token-file <path>` (default the owner token file of the store), `--home <folder>` (not empty) | Switches waking on for one agent. Needs a real terminal: it shows who can wake the agent, how often and what it costs, and does nothing without a typed `yes` |
| `autostart disable` | `[--agent <family/name or id> | --all]` (one of the two), `--token-file <path>` (default the owner token file of the store), `--home <folder>` (not empty) | Switches waking off and takes back what `enable` made; rights allowed by hand stay and are named. After the last agent the program that wakes is ended and its token revoked. Without the service it switches off on this machine with `--all` or an agent id, and says what is left; a name needs the service |
| `autostart stop` | `--store <folder>` (default the installed one), `--token-file <path>` (default the owner token file of the store), `--home <folder>` (not empty) | Stops every start of an agent at once. Needs neither the service nor a token, works twice and stays after a reboot. It does not end a turn that has begun: that goes on in its session, and a line sent at that very moment may still begin one turn. Lists the open starts when a token can be read and the service answers, else says so and still succeeds |
| `autostart resume` | `--store <folder>` (default the installed one), `--token-file <path>` (default the owner token file of the store), `--home <folder>` (not empty) | Lets agents be started again. The service checks that the token is the owner's before the stop is removed |
| `autostart state` | `--store <folder>` (default the installed one), `--home <folder>` (not empty), `--json` | What the program that wakes says now: per agent `ready`, `held`, `off` or `unknown`. Reads one file, needs neither the service nor a token; a file older than 60 seconds says nothing, and then nothing is known |
| `autostart status` | `--store <folder>` (default the installed one), `--token-file <path>` (default the owner token file of the store), `--home <folder>` (not empty), `--json` | Whether starts are stopped, since when, and how many are open, and for each agent that is switched on its state, why, and what to do. Says whether they are stopped whatever the service answers. With `--token-file` the observer token will do |
| `autostart log` | `--store <folder>` (default the installed one), `--token-file <path>` (default the owner token file of the store), `--home <folder>` (not empty), `--json` | Per agent what was started: starts, warm and cold, letters that counted, letters still waiting and the cents reserved, an estimate and not a bill. Covers the starts clean-up still keeps, about 8 days |
| `setup discover` | `--home <folder>` (not empty), `--projects <folder>` (absolute, repeatable), `--mailbox <file>` (absolute, repeatable), `--json` | Says what is already set up, and writes nothing. See [setup](setup.md) |
| `setup link` | `--plan <file>` (absolute, required), `--print`, `--home <folder>` (not empty), `--json` | Adds a short mail section to the instruction files an applied plan names, after one question in your terminal. See [setup](setup.md#setup-link) |
| `setup undo` | `--plan <file>` or `--journal <file>` (with neither, the one record there is), `--dry-run`, `--token-file <path>`, `--home <folder>` (not empty), `--json` | Takes back what apply and link made of one plan, after one question in your terminal. See [setup](setup.md#setup-undo) |
| `setup doctor` | `--round-trip`, `--token-file <path>`, `--home <folder>` (not empty), `--json` | Says whether mail reaches every agent setup made, and what to run for each problem. Changes nothing. See [setup](setup.md#setup-doctor) |
| `setup apply` | `--plan <file>` (absolute, required), `--token-file <path>` (the owner token, read only when the service runs; default the one of the install), `--home <folder>` (not empty), `--json` | Runs the plan after one question in your terminal. See [setup](setup.md#setup-apply) |
| `setup plan` | `--answers <file>` and `--out <file>` (absolute, required), `--token-file <path>` (the owner token, read only when the service runs; default the one of the install), `--home <folder>` (not empty), `--json` | Writes the plan of what would be set up to a new private file and changes nothing else. Exit 13 for refused answers, 14 for failed checks. See [setup](setup.md#setup-plan) |
| `owner recover` | `--home <folder>` (not empty), `--json` | Gives the owner a new token when the token file is lost or was never written. See [install](install.md) |

The `autostart` commands `status`, `state`, `log`, `stop` and `resume` fail on a folder that holds no store, and write nothing there. Their text output gives times as the
local date and time and agents as `family/name` with the id behind it, or the id alone when the names cannot be read;
`--json` gives ids and milliseconds. A service that does not answer within 10 seconds counts as not answering.

A `--home` that is empty, holds only whitespace, or is not an absolute path (it must start with `/`; `~` is not
expanded) is a usage error (exit status 2) for each command that takes it.

`agent add` (see [agents](agents.md)) needs `--store` and the owner token, and writes files under the store
folder and, for a client, under `--home`.

`family migrate` (see [Family migrate](#family-migrate) and [migration](migration.md)) also needs `--store` and the
owner token, and writes the same kinds of files for every agent of a plan.

`agent check` (see [agents](agents.md#checking-the-files-agent-check)) needs `--store` and the agent's own token,
reads files under the store folder and, for a client, under `--home`, and writes nothing. It ends with 12 when a
checked file is not `same`; its other failures take the class of what the service did, as for `agent add`.

### Exit statuses of agent add

`agent add` takes the exit status of the failure it meets, the same classes as the service commands:

| Status | When |
|---|---|
| 0 | The agent was created and its files written |
| 1 | A file or launchd step failed (the principal made so far is disabled, and the error says so), or the failure has no class of its own |
| 2 | The command line is wrong |
| 3 | Nothing is listening on the socket |
| 4, 5, 6, 7, 8 | The service refused the request, with the status of the class of its code (an agent token is 5, `owner_required`; a name with a control character, a backtick, `@` or `$` is 7, `invalid_name`) |
| 10 | The owner token cannot be read |

`family migrate` uses the same classes for a failure caused by the service; a failed check, or a creation or proof
step that the service did not cause, stays 1.

## commline-agent

`commline-agent` does the mail of one agent and nothing else. It is installed beside `commline`, for a client that
runs commands in a sandbox: a rule of the client can allow this program, with one agent's store and token file, to run
outside the sandbox.

```
commline-agent --store <folder> --token-file <agent token file> <command> [options]
```

Both options come first, in this order, as absolute paths. The commands are `send`, `inbox`, `read`, `acknowledge`,
`wait` and `whoami`, with the options of `commline` except these: there is no `--body-file`, `--socket`, `--token-out`
or `help`, `send` takes one `--to`, and no option may be given twice. Anything else is a usage error (status 2),
refused before the token file is read.

The token file must be in the `agents` folder of the store and belong to an agent: a token of the owner, an observer or
the starter, or a file elsewhere, is refused with status 10. Output and exit statuses are those of `commline`.
The program writes no file, and it is built so that the loader takes no variable of the environment
(`DYLD_INSERT_LIBRARIES` and the like).

## Help

```
commline --help
commline <command> --help
commline help [command]
```

`-h` is the same as `--help`. With no command, help prints the whole tree: the commands grouped by who may run them
(any principal, the owner, the machine), each with a one-line summary, the options every service command takes, the
exit statuses and a pointer to this page. With a command, it prints that command's usage line, summary, who may run
it, its positional arguments and its options; a group of options of which exactly one is needed is shown as such.
Words that start several commands (`commline principal --help`) list those commands.

- The tree groups the commands by who runs them: any principal, the owner, or the machine. `install`, `uninstall`,
  `mail-wake enable`, `mail-wake disable` and `owner recover` need no service, and neither do `autostart stop` and `autostart state`. `agent add`, `family migrate`, `autostart resume`, `autostart status` and `autostart log` are owner commands: they take their own
  options (no `--socket`) but ask the service with the owner token. The help of a command names its token: the
  token of its group, the observer token as well for `health` and `principal list`, and no token for `owner init`.
  `setting get` and `setting list` are for any principal.
- Options that cannot be combined are shown as `[--a | --b]` in the usage line and named in a line of the help
  (`--dry-run` and `--json` of `family migrate`; `--timeout` and `--until-mail` of `wait`). The command refuses the
  combination with its own message.
- Help prints to standard output and exits 0. With `--json` it prints the [help document](help-document.md): the catalog of commands, their options and the exit statuses, as one line of JSON.
- Help has no side effects. It connects to nothing, reads no token (file or standard input), makes no host call and
  writes no file, so it works on a machine where commline is not installed and with no store.
- `--help` and `-h` are a help request only where they are options. They are the value of an option that takes a
  value: `send --to <id> --subject <s> --body --help` sends the body `--help`.
- Help wins over a broken command line: `send --bogus --help` prints the help of `send` and exits 0. Without
  `--help`, an unknown option is a usage error as before.
- `help <words>` and `<words> --help` naming no command or group (or a command followed by extra words) exit 2, name
  the words and point at `commline --help`.
- `-h` is a help request wherever it is not the value of an option, so it cannot be passed as a word or a
  positional argument.
- A token given as an argument (`--token`) is refused even with `--help`, and is never printed back.
- The text of the help is not a stable format and may change between versions. A script uses `--json` and the exit
  statuses, never the help text.
- Every usage error (exit status 2) ends with one more line on standard error, `commline: see commline <command>
  --help`, or `commline: see commline --help` when the words name no command.
- `commline --version` is unchanged.

The commands and options that help shows, the command line parser and the list of commands in the
[README](../README.md) all come from one catalog in the program, so they cannot disagree.

## Output

Standard output carries the result only; every diagnostic goes to standard error as
`commline: <code>: <message>`. A command with nothing to show prints `ok`.

With `--json` a result is printed as the JSON document of the [response](service.md) `result`, and a
failure as `{"error":{"code":"...","message":"..."}}` on standard error, one document per run and nothing on
standard output. The exit status is the same in both modes. The convention, every code and the exceptions are on
[the JSON convention page](json.md).

With `--json`, `send`, `inbox`, `read` and `wait` print the [agent documents](agent-documents.md), a stable contract: the same object the service put on the wire, with `version` and `mail_id`. `wait --until-mail --json` prints the `wait` document too, `{"outcome":"mail","version":1}`, once, when mail is pending. `--version --json` prints `{"program_version":"0.1.0","version":1}`; it is recognised only as exactly those two arguments.

In text mode, text chosen by an agent (subject, names, body) is printed with control characters, bidirectional
controls (U+202A to U+202E, U+2066 to U+2069) and the line and paragraph separators (U+2028, U+2029) written as
`\u{...}` escapes; a body keeps its line breaks and tabs. `--json` prints the text exactly.

## Health report

`commline health --json` prints the [health document](health.md), a stable contract. With no service listening it exits 3 at once, without retrying, and prints `{"error":{"code":"service_unreachable","message":"..."}}` on standard error. `health` and `principal list` also accept the observer token.

The text form:

`commline health` prints, in this order: `started:` (milliseconds since 1970), `storage:` (bytes used of the budget
and the warning percent), one `warning: <name>` line per active warning (`storage_budget`), one `pending: <principal>`
and count line per principal with pending mail, `not listening with pending: <count>` (the principals that have
pending mail and no parked `wait`), `overdue: <count>` followed by one `message`, `recipient`,
`<age>s` line (tab separated) for each of the oldest overdue deliveries (at most `messaging.page_size`), and
`last cleanup:` with its time and the three counts, `failed` after the time when the run failed, or `none` when no
cleanup has run since the service started.

## Principal list

`commline principal list [--family <name>]` is for the owner. It prints one line per principal, sorted by family,
then role (no role first, then by label), then name, with tab separated fields (the role field is empty without one):

```
<id>  <family>  <role>  <name>  enabled|disabled  pending <n>  listening since <ms>|not listening
```

`pending` is the number of deliveries to the principal that nobody has acknowledged. `listening since` carries the
time (milliseconds since 1970) at which the oldest `wait` of that principal that is parked in the service started.
With `--json` the output is an array of objects with these fields:

| Field | Type | Meaning |
|---|---|---|
| `id` | string | The principal id |
| `family` | string | Its family |
| `role` | string or null | Its role, a free label; `null` without one |
| `name` | string | Its name |
| `enabled` | boolean | `false` for a disabled principal |
| `pending` | integer | Deliveries to it that nobody has acknowledged |
| `listening_since_ms` | integer or null | Since when it waits for mail; `null` when it is not listening |
| `reach` | string | How new mail reaches it now: `wakes`, `turn_end` or `none`, see [health](health.md#reach) |
| `session` | object or null | The client session it last reported, with the fields of `principals[].session` in [health](health.md); `session_id` is `null` for the observer |

The listening state is kept in the memory of the service only. It is not written to the database and does not
survive a restart of the service; a waiter that reconnects after a restart is listening again. A `wait` that ends
(mail, timeout or a disconnect) stops counting at once. The command shows who is waiting, not whether the
session behind the waiter is alive.

A `--family` with no principal is refused with exit status 6 and `no principal in family <name>`. `health
--family` is refused the same way; `rule list --family` is not, because a family may exist without a rule.

## Family migrate

```
commline family migrate --store <folder> --plan <file> [--dry-run | --json] [--home <folder>]
                        [--token-file <path>]
```

It needs the owner token, like `agent add`. The plan file names one family and its agents (see
[migration](migration.md) for the format and the checklist). The command checks, creates, then proves.

- `--dry-run` runs the checks and prints what would be created, one line per agent. It creates nothing and sends
  nothing.
- `--json` prints the report below as one JSON object on one line. `--dry-run` with `--json` is a usage error
  (exit 2): the dry run has no report.
- Without either, the text report is printed: a `family:` line, then for each agent a `<role> <name>: principal
  <id>` line (only the name without a role) followed by its `token file:`, `instructions:` and, when it has one, `command:` lines, and a closing
  `counts:` line.

Exit statuses of this command. A status from 3 to 8 means the service caused the failed check, creation or proof
step; the name and the meaning are those of [the table](#exit-statuses). No other status is used, 9, 11 and 12 included:

| Status | When |
|---|---|
| 0 | The checks passed, the agents were created and the proof held. A dry run that found no fault |
| 1 | A check failed (nothing was created), an agent could not be created (the ones already created in this run are disabled), a proof step failed (the principals are left enabled), or a signal stopped the run (see [interrupted runs](migration.md#when-a-run-is-interrupted)). The reason is on standard error |
| 2 | The command line is wrong, or the plan file is refused: standard error names the file and the field |
| 3 | Nothing is listening on the socket: the service is not running |
| 4 | The service refused a token: the owner token is unknown or revoked |
| 5 | The service refused the operation for this token (permission) |
| 6 | The service did not find something the plan names (for example a family or a principal) |
| 7 | The service refused a value of the plan: a name, a rule or a limit |
| 8 | The answer on the socket was not a valid answer, or the service reported a protocol fault, a full inbox or a full store |
| 10 | The owner token cannot be read |

A run that failed or was stopped after it had given read grants names every grant id in its message and says
whether it was revoked; under `--json` the error object also has [`grants`](json.md#grants-of-a-failed-family-migration).

A problem in the plan is a usage error, a problem found while checking, creating or proving is a failure. Standard
error carries ids and paths only, never a token. A failed check lists every fault it found.

### The plan file

A JSON object with `family` and `agents`. A plan has one agent or more, and none of them is special. Each agent
has `name` and, optionally:

- `role`: a free label that gives no right; not empty, without spaces at an end;
- `client`: `claude-code`;
- `reads_family`: `true` creates a read grant of that agent on its own family, the same as
  `commline grant add` (see [access](access.md)).

A plan written for 0.1, with one agent of role `head`, still runs once that agent says `reads_family`. Without it
the plan is refused, because the role no longer gives the right to read the family: write `true` to keep it, or
`false` to leave it out. A field that is not in the format is refused. `family`, every `name` and every `role` must not be empty, must not contain control, format or line separator characters, backticks, `@` or `$`,
and must not start or end with whitespace: the service stores them trimmed, so a padded name would be taken for a
new name by the check for an enabled principal of the same name and then be created as a second one. Two names
that give the same mail command file name are refused. Every refusal exits 2 and names the file and the field,
for example `plan.json: agents[1].name: must not start or end with whitespace`.

### The JSON report

The report is a stable contract with the rule of the [health document](health.md#stability-rule): it has a
version, this page describes version 1, fields are only added within a version, and a reader ignores a field it
does not know. Renaming or removing a field, or changing its type or meaning, needs version 2.

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | `1` |
| `family` | string | The family of the plan |
| `agents` | array | One entry per agent, in the order of the plan file |
| `agents[].name` | string | The agent name |
| `agents[].role` | string or null | Its role, a free label; `null` without one |
| `agents[].principal_id` | string | The principal id |
| `agents[].token_file` | string | Path of the token file (mode 0600) |
| `agents[].instruction_file` | string | Path of the instruction file (mode 0600) |
| `agents[].command_file` | string or null | Path of the mail command file; `null` for an agent without a client |
| `counts.agents_planned` | integer | Agents in the plan |
| `counts.agents_created` | integer | Principals created by the run |
| `counts.agents_enabled` | integer | Principals created by this run that are enabled when the proof ends |
| `counts.messages_sent` | integer | Messages the proof sent, counted from the service's answers |
| `counts.messages_acknowledged` | integer | Messages the proof acknowledged |
| `counts.pending_at_end` | integer | Deliveries to the principals created by this run still pending when the proof ends; `0` when the proof held. A disabled principal of an earlier run is not counted |

When the run fails under `--json`, the failure is one error document on standard error, as for every other command
(see [the JSON convention](json.md)).

## Exit statuses

The table is on [the exit codes page](exit-codes.md#commline), one page for every program. A failure is never 0.
