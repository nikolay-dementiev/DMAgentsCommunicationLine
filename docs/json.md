# The JSON convention, version 1

`commline ... --json` prints JSON for a program to read. This page is the one place that says what that
JSON looks like, what a failure under `--json` looks like, and which outcomes are exceptions. The documents of
single commands have their own pages: [agent documents](agent-documents.md) for `send`, `inbox`, `read` and
`wait`, the [whoami document](agent-documents.md#whoami) for `whoami`, [health](health.md) for `health`, the [settings list](settings.md#the-settings-list-document) and [settings audit](settings.md#the-settings-audit-document) documents for `setting list` and `setting audit`, [the command page](cli.md#family-migrate) for the report of
`family migrate`, the [discover document](setup.md#the-discover-document-version-1) for `setup discover`, the [plan document](setup.md#the-plan-document-version-1) for `setup plan`, the [apply document](setup.md#the-apply-document-version-1) for `setup apply`, the [link document](setup.md#the-link-document-version-1) for `setup link`, the [undo document](setup.md#the-undo-document-version-1) for `setup undo`, the [doctor document](setup.md#the-doctor-document-version-1) for `setup doctor`, the [agent check document](agents.md#the-agent-check-document) for `agent check`, and the [host commands](#host-commands) below for `install`, `uninstall`, `owner recover` and
`agent add`. `autostart status`, `autostart log` and `autostart state` print the [autostart status](#autostart-status), [autostart log](#autostart-log) and [autostart state](#autostart-state) documents. The catalog of commands, their options and the exit statuses is the [help document](help-document.md).

## Stability rule

A document that a command prints has a version, the integer field `version`. This page describes convention
version 1, and the stability rule is the one of the [health document](health.md#stability-rule):

- Within version 1 fields are only added. A reader ignores a field it does not know.
- Renaming or removing a field, or changing its type or its meaning, needs version 2.
- The error codes below are names that scripts test. Within version 1 a code is added, never renamed or removed.
  The text of a message is for a person and is not a contract.

The error document is the one document without a `version`: it is told apart by its only key, `error`.

## Conventions

- Field names are `snake_case`.
- An instant is an integer number of milliseconds since 1970-01-01 UTC, in a field whose name ends in `_ms`.
- An id is a string, the same string the text form prints.
- A document is printed as one line of JSON followed by a line break.

## A failure under `--json`

When a command that was given `--json` fails, it prints exactly one document on standard error and nothing on
standard output, and exits with the same status as it does without `--json` (see
[exit statuses](cli.md#exit-statuses)):

```json
{"error":{"code":"service_unreachable","message":"the service is not reachable: ..."}}
```

- `code` is one of the codes in the table below: a code of the command line, or the code of a request the service
  refused (see [service](service.md)).
- `message` is a sentence for a person.
- This holds for every failure, usage errors included: a command line that is wrong and also asks for `--json`
  answers with a document and exit status 2. `--json=1` counts as asking for it, because the command line is then
  wrong about `--json` itself. `--json` taken as the value of another option (`--token-file --json`) is not the
  flag.
- A line about something the command goes on after, such as the one `wait --until-mail` prints each time it tries
  the service again, is not printed under `--json`: one run prints one document.
- Without `--json` a failure is the text lines of [the command page](cli.md#output), unchanged.

Every command takes `--json`, except where the command page says that a flag does not apply (`family migrate
--dry-run --json` is a usage error, because a dry run has no report).

### Grants of a failed family migration

The error object of `family migrate` has one more field, `grants`, when the run had given at least one read grant
before it failed or was stopped: an array with one object per grant.

| Field | Type | Meaning |
|---|---|---|
| `id` | integer | The grant id, as `grant list` shows it |
| `principal_id` | string | The reader of the grant |
| `revoked` | boolean | `true` when the run revoked it; `false` when it is still live or the revocation failed |

A grant whose reply was lost and that could not be listed has no known id: the message says that it may exist.

## Error codes

The table is stable. The status is the exit status of the command. The first part lists the codes of the command
line, the second the codes of the service, with the status of their class.

| Code | Status | Meaning |
|---|---|---|
| `usage` | 2 | The command line is wrong. Nothing was sent |
| `plan_refused` | 2 | `family migrate` refused its plan file |
| `answers_refused` | 13 | `setup plan` refused its answers file, or `setup apply`, `setup link` or `setup undo` its plan file (`reason` `plan_invalid`). The object has `reason`, `file` and `field`; see [setup](setup.md#refused-answers) |
| `plan_checks_failed` | 14 | `setup plan` made no plan for this machine. `failures` lists every check with `code`, `field` and `reason`; see [setup](setup.md#failed-checks) |
| `apply_refused` | 15 | `setup apply` or `setup link` changed nothing. The object has `reason` and `file`; see [setup](setup.md#setup-apply) |
| `apply_incomplete` | 16 | `setup apply` or `setup link` stopped after it had begun. The object has `reason` and `file`; run the command again |
| `undo_refused` | 15 | `setup undo` changed nothing. The object has `reason` and `file`; see [setup](setup.md#setup-undo) |
| `undo_incomplete` | 16 | `setup undo` stopped after it had begun. The object has `reason` and `file`; run the command again |
| `token_input` | 10 | The token file is missing, unreadable, not private or empty, or no token was supplied |
| `token_file_not_created` | 1 | The file named by `--token-out` could not be created |
| `token_not_saved` | 1 | The credential was issued and its token could not be saved |
| `service_unreachable` | 3 | Nothing is listening on the socket |
| `invalid_response` | 8 | The answer was not a response, a credential answer carried no token, or `wait --until-mail` was answered 10 times in a row with something that is neither mail nor a timeout |
| `mail_id_not_honoured` | 8 | A service that does not know Mail-Ids stored the message without the one that was asked for |
| `socket_path_too_long` | 1 | The socket path is longer than the system allows |
| `not_installed` | 11 | `wait --until-mail` found no store folder |
| `host_command_failed` | 1 | A command that works on the machine failed, in a way that has no code of its own |
| `commline_failed` | 1 | `commline` failed in a way that has no code of its own, such as an answer it could not encode |
| `bad_request` | 8 | Unknown operation, missing or mistyped argument, not a request |
| `frame_too_large` | 8 | The frame is larger than `service.frame_max`, or one event of `events` is larger than a frame alone |
| `token_required` | 4 | The request carries no token |
| `unknown_token` | 4 | The token is not known or is malformed |
| `token_revoked` | 4 | The credential was revoked |
| `principal_disabled` | 4 | The principal is disabled |
| `owner_required` | 5 | The operation needs the owner token |
| `agent_required` | 5 | The operation needs a principal token |
| `recipient_refused` | 5 | The send policy refuses a recipient |
| `unknown_principal` | 6 | No such principal |
| `unknown_family` | 6 | The family named has no principal |
| `unknown_recipient` | 6 | A recipient does not exist |
| `message_unavailable` | 6 | No such message, or it may not be read by the caller |
| `unknown_grant` | 6 | No such grant |
| `unknown_key` | 6 | No such setting |
| `starter_required` | 5 | Only the starter token may call this |
| `unknown_start_rule` | 6 | No such start rule |
| `unknown_start` | 6 | No such start |
| `start_ended` | 7 | The start was reported `not_posted`: `posted` contradicts it and changes nothing |
| `invalid_name` | 7 | A blank family, name or role, or one with control characters, backticks, `@` or `$` |
| `invalid_rule` | 7 | A blank rule or grant field, or a start rule whose source is the agent itself |
| `unsupported_start_kind` | 7 | A kind of start that does not exist |
| `invalid_page_limit` | 7 | The page size asked for is outside what is allowed |
| `invalid_setting` | 7 | A messaging limit the settings catalog cannot supply |
| `no_recipients` | 7 | The message has no recipient (see [messaging](messaging.md)) |
| `too_many_recipients` | 7 | A message with more distinct recipients than `wire.recipients` |
| `recipient_inbox_full` | 8 | A recipient already has the most pending deliveries it may have |
| `too_many_waiters` | 8 | The caller or the service already has the most parked waits allowed |
| `too_many_followers` | 8 | The caller or the service already has the most runs that follow the event stream allowed |
| `too_many_connections` | 8 | The service has no free place for the request; try again shortly |
| `storage_full` | 8 | The storage budget is reached, so `send` is refused |
| `subject_too_large` | 7 | The subject is longer than `messaging.subject_max` bytes |
| `body_too_large` | 7 | The body is longer than `messaging.body_max` bytes |
| `expiry_in_the_past` | 7 | A grant that has already expired |
| `scope_not_allowed` | 7 | The setting cannot be set in the scope given |
| `subject_required` | 7 | The scope given needs a subject and none was given |
| `subject_not_allowed` | 7 | The scope given takes no subject and one was given |
| `invalid_value` | 7 | The value is not valid for that setting |
| `duplicate_mail_id` | 7 | The sender already used this Mail-Id for a message that is still stored |
| `invalid_mail_id` | 7 | The Mail-Id is not a UUID in the `8-4-4-4-12` form |
| `position_unknown` | 7 | `events --after` names a position higher than any the store ever gave: the store was replaced or restored from a copy. Start again from the beginning |
| `internal` | 1 | Anything unexpected |

No code of the command line is spelled like a code of the service, so a script can tell them apart by the name.

## Host commands

`install`, `uninstall`, `owner recover` and `agent add` print one document on standard output when they succeed
under `--json`. Each is version 1 with the stability rule above, and none holds a token: only the path of the
file that does. A failure is the error document of the table above: `host_command_failed` (1) for a failure on
the machine, or the code of the service when `agent add` was refused (for example `owner_required`, 5, for an
agent token, and `invalid_name`, 7). The text form of every command is unchanged.

### `install`

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | `1` |
| `upgraded` | boolean | `true` when an installation was already there |
| `home` | string | The home folder the command worked in |
| `programs` | string | The folder the two programs were copied to |
| `store` | string | The store folder |
| `socket` | string | The path of the service socket |
| `owner_token_file` | string | The path of the owner token file |
| `owner_token_issued` | boolean | `true` when this run issued the owner token |
| `mail_only` | boolean | `true` under `--mail-only` |
| `mail_programs` | string or null | The folder the mail programs were placed in; `null` when the installed `commline` ran the install and left them as they are |
| `mail_rollback` | string or null | The folder that keeps the files of a mail install made by hand which this run took over |

Under `--mail-only` there is no service, so `programs`, `store`, `socket`, `owner_token_file` and `owner_token_issued` are `null`.

### `uninstall`

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | `1` |
| `home` | string | The home folder the command worked in |
| `store` | string or null | The store folder; `null` when only the mail programs were installed |
| `store_deleted` | boolean | `true` when `--delete-data` removed it |
| `removed` | array of strings | The paths removed, in the order of removal |
| `mail_rollbacks` | array of strings | The folders with the files of a mail install made by hand, which are kept |

### `owner recover`

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | `1` |
| `home` | string | The home folder the command worked in |
| `owner_token_file` | string | The path of the file that now holds the new owner token |

### `agent add`

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | `1` |
| `family` | string | The family of the agent |
| `name` | string | The agent name |
| `role` | string or null | A free label that gives no right |
| `principal_id` | string | The principal id |
| `token_file` | string | Path of the token file (mode 0600) |
| `instruction_file` | string | Path of the instruction file (mode 0600) |
| `command_file` | string or null | Path of the mail command file; `null` for an agent without a client |

## Autostart

A failure is the error document. The instants are milliseconds since 1970-01-01 UTC.

### `autostart status`

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | `1` |
| `stopped` | boolean | `true` while the stop file is there, or cannot be checked |
| `stopped_since_ms` | integer or null | When the stop was set; `null` when not stopped, or when not known |
| `open_starts` | integer or null | How many starts have not ended; `null` when no token was read or the service did not answer |
| `agents` | array | One object per agent that is switched on: `agent` (id), `state` (`ready`, `held`, `off`, `unknown`), `reason` (string or null) and `todo` (a sentence for a person, not a contract) |

### `autostart state`

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | `1` |
| `known` | boolean | `false` when the program that wakes wrote nothing in the last 60 seconds, or when it cannot reach the service; then every agent is unknown |
| `stopped` | boolean | `true` while the stop file is there, or cannot be checked |
| `agents` | array | When `known`: `agent` (id), `state` and `reason` of each agent the program lists; an agent it does not list is `off` |

### `autostart log`

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | `1` |
| `agents` | array | One object per agent that has a start still kept, by id: `agent`, `starts`, `warm`, `cold`, `letters` (that counted at the reservations), `letters_left` (seen by a start and still waiting), `estimated_cents` (what was reserved for the starts that were not `not_posted`; a weight for admission, not a bill) |

## Exceptions

These are the places where `--json` does not follow the rules above. They are part of the contract.

- `principal list --json` prints a bare array of objects, not an object with a `version`. It is the one document
  that is not an object.
- `wait --json` that ends without mail exits 9 and prints the `wait` document, `{"outcome":"timeout","version":1}`,
  on standard output and nothing on standard error. A wait that timed out is a non-zero exit that is an outcome,
  not a failure, so there is no error document.
- `agent check --json` that finds a file that is not `same` exits 12 and prints the `agent check` document, with
  `"ok":false`, on standard output and nothing on standard error. Like the timeout of `wait`, a difference is an
  outcome, not a failure, so there is no error document. When every file is `same` it exits 0 with `"ok":true`.
- `events --json` prints one object per line, as it goes, not one document. A failure comes as the error document on
  standard error after the lines already printed. See [events](events.md).
- `--version --json` prints `{"program_version":"0.5.0","version":1}` and exits 0. It is recognised only as exactly
  those two arguments, in either order. `--version` alone still prints the bare version string.
- `--help`, `-h` and `help` print text and exit 0 without `--json`. With `--json` they print the [help document](help-document.md) on one line and exit 0. Up to 0.1 a `--json` beside `--help` was ignored and the text was printed; since 0.2 it asks for the document. Words that name nothing are a usage error, the error document with exit 2.
- A process that is killed by a signal has no status of its own and prints nothing: no document can be promised.
