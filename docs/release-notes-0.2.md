# CommunicationLine 0.2.0

Version 0.2 moves every agent family onto commline. `commline --version` and `commline-service --version` print
`0.2.0`. The sections follow the order in which the work was done.

Read this first:

- **A role no longer gives a right** (schema 10, [below](#roles-are-labels)). The one silent narrowing: an older
  `commline` that creates a principal with `--role head` against a 0.2.0 service gets a label and no right to read
  the family. `commline` and `commline-service` are installed together.
- `--role head` on any 0.2.0 command, `agent add` and `principal create` included, makes a label only and exits 0.
  Reading the family needs a read grant (`commline grant add`) or `"reads_family": true` in a family plan.
- The schema goes from 6 (0.1.0) to 10. The new service migrates the store when it starts; there is no way back to
  a 0.1.0 service on the same store.

## W1: who exists and who listens

The owner can see who exists in each family and who is listening right now.

- `commline principal list [--family <name>]` prints one line per principal: id, family, role, name, `enabled` or
  `disabled`, `pending <n>` and `listening since <ms>` or `not listening`. `--json` prints an array of objects.
- `commline rule list --family <name>` keeps only the rules that send from the family or into it.
- `commline health --family <name>` keeps `pending` and `overdue` to the recipients of the family. Storage,
  warnings, the start time and the last cleanup stay global. A new line, `not listening with pending: <n>`, counts
  the principals that have pending mail and no parked `wait`; it appears with and without `--family`.
- A `--family` with no principal is refused with exit status 6 and `no principal in family <name>` for
  `principal list` and `health`.
- Wire: the operation `principal.list`, the optional `family` argument of `rule.list` and `health`, the result
  field `not_listening_with_pending` of `health` and the error code `unknown_family` (not found).

All of these need the owner token; an agent token is refused. No token appears in any output.

The listening state lives in the memory of the service. It is not stored, does not survive a restart, and a waiter
that reconnects after a restart is listening again. It says that a `wait` is parked, not that the session behind
it is alive. The text form is not yet a stable contract; the JSON form becomes stable in W3.

## W2: limits for many agents

The service keeps working with many agents, and the owner can always reach it.

- Connections: past `limits.connections` a client is answered `too_many_connections` instead of seeing the socket
  closed. The service raises its open-file limit at start and fits `limits.connections` under it; when the
  configured number does not fit it uses the smaller one and writes a line to standard error.
- Owner reserve: `limits.connections.owner_reserve` keeps places that only an owner request can use, taken by a
  request and not by a connection, so neither a flood of agent requests nor idle connections can lock the owner
  out for longer than one request deadline.
- Deadline: `service.request_deadline` now also bounds writing the response, so a client that does not read
  cannot hold a thread.
- Parked waits re-check their token every `messaging.wait_recheck` seconds; a revoked or disabled token ends the
  wait within that time.
- Storage: at `storage.refusal_percent` of `storage.budget` `send` is refused with `storage_full`; everything else,
  cleanup included, keeps working. The health report shows the field `storage.refusal_percent` and the warning
  `storage_full`.
- Activity log: repeated refusals are recorded once per `limits.activity.refusal_window`, with a `suppressed:<n>`
  count, and cleanup keeps at most `retention.activity.max_rows` records. The records of `wait` and
  `health.cleanup` are written after the work, so a full disk cannot undo a finished cleanup; when the cleanup
  record is lost, `health` warns `cleanup_not_recorded`.
- Inbox quota: schema version 7 keeps a count of pending deliveries per recipient, read under the write lock, so
  two concurrent sends cannot go over `quota.messages.assigned_per_principal`.
- `commline agent add` runs one after another when started together: the manifest is read and written under a lock.

New error codes, both of class request (exit status 8): `too_many_connections`, `storage_full`. New settings keys:
`limits.connections.owner_reserve`, `retention.activity.max_rows`, `limits.activity.refusal_window`,
`storage.refusal_percent`, `messaging.wait_recheck`.

Known limits of v0.1 that this closes: no flood control for the activity log; no reserve of connection slots for the
owner; no storage budget that refuses writes; parked waits not re-authenticated; the pending count not taken under
the write lock; cleanup on a full disk (the cleanup record no longer rolls the cleanup back); the unlocked manifest
update in `agent add`.

Known limits of W2:

- A refusal is recorded once per window for each outcome, not for each actor, so one noisy client can hide the
  same outcome from another inside the window; only the count of the hidden ones is kept. Keying by actor is not
  done in 0.2.
- Continuous integration builds with the Xcode 26.6 of the `macos-26` image (Swift 6.3). The development
  machine uses Swift 6.4; the image has no Xcode with Swift 6.4, so the code is kept buildable on 6.3 and CI
  does not select another toolchain.

## W3: a stable health document and a read-only token

A program that is not an agent can watch the system.

- The health document is version 1 and a contract: [health](health.md) lists every field. Within the version
  fields are only added; a test compares the document with that page in both directions. New fields: `version`
  and `principals` (the same entries as `principal list`, so a dashboard needs one call).
- Presence: each principal in the document shows `listening_since_ms`, the start of its oldest parked `wait`, or
  `null`.
- `commline health --json` with no service listening exits 3 at once, without retrying, with
  `{"error":{"code":"service_unreachable",...}}` on standard error.
- The observer credential: `commline observer issue --token-out <path>` and `commline observer revoke`. The token
  reads `health` and `principal list` and nothing else; it is not a principal. Wire: `observer.issue`,
  `observer.revoke`. Schema version 8 adds the table `observer_credential`.
- The owner can always reach the service: a connection that sends nothing is closed after 2 seconds and, when 16
  of them are waiting, the oldest is shut down for a newcomer, so a process that opens connections and stays silent
  no longer keeps the owner out (this closes the W2 limit on connections held to be classified). At most 32
  connections past the limit are held (16 before).
- The agent share of the connection places is pinned by a test: with the default reserve, agents can park only
  `limits.connections` minus `limits.connections.owner_reserve` waits.

No new error codes and no new settings keys. Every request of an observer is recorded in the activity log under
the actor `observer`, a successful read included.
- The connection deadlines (`service.request_deadline` and the classification deadline) run on a timer thread of the
  service, not on the shared dispatch pool, so a busy or blocked pool can no longer delay a cut. Before this a
  runner with the pool full of blocked work never cut a silent connection.

Known limits of W3:

- A request with any non-agent operation name takes an owner reserve place before its token is checked, so a
  process of the same user that loops `health` can keep reserve places busy for longer than the owner's own
  requests need. The service has no per-process limit.
- The oldest silent connection is closed first, whoever it belongs to: under a flood the owner's own half-sent
  request can be the one closed, and the command line then tries again.
- `observer.issue` is serialised by the store's write lock; there is no test that runs two issues at once.

## W4: moving a family

- `commline family migrate --store <folder> --plan <file> [--dry-run | --json] [--home <folder>]` creates the
  head and the agents of a plan file (family, one head, the other agents, an optional client for each), then
  proves the mail with their new token files: every member sends to the head, the head reads and acknowledges,
  the head sends to every member, every member reads and acknowledges. It then lists the family and checks that it
  is exactly the planned agents, all enabled, with nothing pending, and that every file written is private and
  holds no token where none belongs.
- `--dry-run` runs the same checks and creates nothing. It is a usage error with `--json`.
- A check that fails creates nothing and lists every fault. An agent that cannot be created disables the ones the
  run already made. A failed proof leaves the principals enabled and names the step; `docs/migration.md` says what
  to do next.
- `--json` prints the report as one object, a stable contract with the rule of the health document (version 1,
  fields only added). See [the command](cli.md#family-migrate).
- The written checklist for the owner, with the rollback order (drain, check that nothing is pending, disable
  last), is [migration](migration.md).

Contracts added in W4: the command and its flags, the plan file format, the text and JSON reports, and the use of
exit statuses 0, 1, 2 and 10 by this command (a plan problem is 2; a failed check, creation or proof is 1).
No new exit status, error code, settings key, wire operation or schema change.

## W4a: the Mail-Id and the agent documents

- A message has a Mail-Id: a name its sender gives it and keeps, so that the sender can say later which message it
  meant. `commline send --mail-id <uuid>` sets it; without it the Mail-Id is the message id. It is a UUID, stored in
  lower case, unique per sender and never changed. A second send with the same one is refused with
  `duplicate_mail_id` and leaves nothing behind (no message, no delivery, no waiter woken); a malformed one with
  `invalid_mail_id`. Both are exit status 7. After the cleanup deletes an acknowledged message, the sender may use
  its Mail-Id again.
- Schema version 9 adds the Mail-Id to every message. Messages that are already stored keep their own id as their
  Mail-Id, nothing is lost, and the database refuses a message without one.
- `send`, `inbox`, `read` and `wait` answer with versioned documents that agents can rely on, in
  [agent documents](agent-documents.md): version 1, fields only added, and a test that compares each document with
  the page in both directions. `--json` prints the same object the wire carries. New fields: `version` in all four,
  and `mail_id` in `send`, in each `inbox` entry and in `read`.
- `inbox` prints the Mail-Id as a fifth column after the subject, and `read` prints a `Mail-Id:` line after
  `Subject:`.
- `commline send --mail-id` against a service that does not know Mail-Ids: the message is stored without it, and the
  command exits 8 and names the id the message was stored under. It never sends again.

Contracts added in W4a: schema version 9; the optional wire argument `mail_id` of `send`; the error codes
`duplicate_mail_id` and `invalid_mail_id`; the documents of `send`, `inbox`, `read` and `wait`; `send --mail-id`, the
Mail-Id in the text of `inbox` and `read`, and exit status 8 for an answer that lacks the Mail-Id that was asked for.
Unchanged: the exit statuses and their meanings, every other error code, wire operation and command, the settings
keys, the text of `send`, `wait` and `acknowledge`, and the files `agent add` writes.

## CLI-1: one catalog, help, and the command section of the README

- Every command (the 25 that ask the service and the 5 that run on the machine) is declared once in a catalog: its
  words, a summary, who may run it, its positional arguments and its options, with the ones it requires and the
  groups of which exactly one is needed. The parser, the checks of required options and the help text come from it;
  the lists of options and the usage strings that were kept by hand are gone.
- `commline --help`, `commline <command> --help`, `-h` and `commline help [command]` print help to standard output and
  exit 0, with no connection, no token read and no host call. See [the command](cli.md#help).
- The help says who may run each command and which token it takes: `agent add` and `family migrate` are owner
  commands (they ask the service), only `install`, `uninstall` and `owner recover` need no service, `setting get` is
  for any principal, `owner init` needs no token, and `health` and `principal list` accept the observer token. The
  options that cannot be combined are shown as such in the help.
- Every usage error (exit status 2) ends with a line that points at the help of the command, or at `commline --help`.
- The README opens with a section on the `commline` command: one example line for every command and its `--json`
  form, or the note that it has none yet. A test fails when a command of the catalog has no entry there.

Contracts added in CLI-1: the help requests and where they print, their exit status and the absence of side effects;
the pointer line on usage errors; the README section and the rule that every command has an entry in it; the public
read-only listing `CommandSpecs` of the `CommunicationLineCLI` module (`CommandSpec`, `OptionSpec`,
`PositionalSpec`, `CommandAudience`, `TokenRequirement`). The text of the help is not a contract.
Unchanged: what any command line does apart from help and the pointer line, the `--json` output, the exit statuses,
the error codes, the wire, the schema and the settings keys. Required options and groups of which exactly one is needed are now checked before the socket is looked up and the token is read, so a command line that
lacks one exits 2 where an unreadable token used to exit 10 first. A usage error that used to print a hand-written usage
line for a host command now says which option does not apply and prints the usage line generated from the catalog.

## CLI-3: the JSON convention

Every command line that asks for `--json` now ends in exactly one document: its result, or one error document on
standard error. [The JSON convention](json.md) lists the conventions, every error code with its exit status, and the
exceptions.

- Under `--json` every non-zero exit prints `{"error":{"code","message"}}` on standard error, with nothing on
  standard output and the same exit status as the text form. This includes usage errors and `family migrate --json`;
  the retry notices of `wait --until-mail` are not printed. The codes of the command line are new: `usage`,
  `plan_refused`, `token_input`, `token_file_not_created`, `token_not_saved`, `service_unreachable`,
  `invalid_response`, `mail_id_not_honoured`, `socket_path_too_long`, `not_installed`, `host_command_failed` and
  `commline_failed`; none is spelled like a code of the service.
- `wait --until-mail --json` prints the `wait` document, `{"outcome":"mail","version":1}`, and exits 0.
- `--version --json` prints `{"program_version":"0.2.0","version":1}`, only as exactly those two arguments, in
  either order. `--version` alone is unchanged.
- `--home` must be an absolute path, as a usage error (exit status 2): `--home rel`, `--home ./x` and `--home=~/x`
  are refused, in both forms of the option.
- Documented exceptions: `principal list --json` is a bare array; a `wait --json` timeout exits 9 with the `wait`
  document and no error document; help prints text.

Contracts added in CLI-3: the error document and its codes, the document of `wait --until-mail --json`, the
document of `--version --json`, and the rule for `--home`. Unchanged: the text of every command, the exit status
numbers, every success document, the wire codes, the wire and the schema.

## Host commands and their own home

The launchd label is one for the whole account. `install`, `uninstall` and `owner recover` now stop the loaded
service only when launchd reports the plist and the program of the home they work in. A loaded service of another
home, or an answer of launchd that cannot be read, makes the command fail with exit status 1 before it writes,
removes or stops anything; before this change the command stopped whatever was loaded. The error says how to stop
the service by hand. See [install](install.md#which-service-is-stopped).

`owner recover` now reads the plist of the home before it changes anything, and fails with exit status 1 when that
file does not start this home's service on this home's store, or cannot be read; before this change it loaded
whatever the file named. See [install](install.md#recovering-the-owner-token).

An empty `--home`, or one of whitespace only, is now a usage error (exit status 2) for every command that takes the
option; before this change it was accepted as a path.

No new exit status, setting, wire operation or schema change.

## CLI-5: JSON for the host commands, exit statuses by class, bounded waiter

- `install`, `uninstall`, `owner recover` and `agent add` take `--json` and print one document on success (version 1,
  no token in it). The fields are in [the JSON convention](json.md#host-commands). The text form is unchanged.
- `agent add` and `family migrate` exit with the class of the failure when the service caused it: 3 when nothing
  listens, 4 to 8 for a refusal, as the service commands do. A failure on the machine is still 1. Before this
  both exited 1 for everything. Under `--json` the error document carries the matching code.
- The service refuses a family or name with a control character or a backtick, with `invalid_name` (exit 7), in
  every client of the service and not only in `commline`. The same rule was already applied by the command line.
- Host command failures say what launchd did and whether the service runs: a failure after the service was
  stopped, a start that failed (with launchd's reason), an `owner recover` that replaced the token and could not
  start the service, and an answer of launchd that cannot be read. A failed `uninstall` after the stop says that
  the service is stopped. See [install](install.md#exit-statuses).
- `wait --until-mail` gives up after 10 answers in a row that are neither mail nor a timeout, with
  `invalid_response` and exit 8, instead of waiting for ever. A timeout, or a service that was
  unreachable in between, starts the count again.
- A token file that cannot be read names the reason of the system (for example `Permission denied`) in the text
  of exit 10 and in its error document.

Contracts added in CLI-5: the four host documents, the exit statuses of `agent add` and `family migrate` by class,
the refusal of control characters and backticks by the service, the bound of the waiter, and the text of the
token-file failure and of the host failures above. Unchanged: the wire, the schema, the instruction and command
file templates, every existing success document and text of the service commands, and the codes and statuses of
[the JSON convention](json.md) except the rows that were widened.

## CLI-6: whoami, inbox --all, and the owner check of family migrate

- `commline whoami [--json]` tells any token what it is: for a principal its id, family, role, name, whether it is
  listening, how many messages wait for it, the operations it may call, the families it may send to and the read
  grants that apply to it now; for the owner and the observer their kind and the operations they may call. It
  answers for every kind of token, and a token that is refused is refused as for any other command. The document
  is version 1: [whoami document](agent-documents.md#whoami). Wire: the operation `whoami`, with no arguments;
  it is recorded in the activity log like any other operation. Schema: unchanged.
- `commline inbox --all` follows the cursor itself and prints every message once, with no `next:` line, instead
  of one page. Nothing is printed when a later page fails, a service whose cursor does not advance (equal to the one sent, lower,
  or an empty page that still has a cursor) ends the command with exit status 8 (`invalid_response`), and `--all` with `--after` is a usage error (exit status 2).
  With `--json` it prints the inbox document with every entry and `"next": null`. `commline inbox` without
  `--all` is unchanged, except that its usage line now shows `--all`.
- `family migrate` checks the owner token with `whoami` instead of an owner-only read. The refusals, their text,
  causes and exit statuses are the same as before. `commline` and `commline-service` are installed together; a
  newer `commline` cannot run the `family migrate` preflight against an older service, which does not know
  `whoami`.

Contracts added in CLI-6: the operation and document `whoami`, `commline whoami`, the option `--all` of
`commline inbox`, and the usage line of `inbox`. Unchanged: the schema, every other operation, document and text,
the instruction and command file templates, and the exit statuses and codes of `family migrate`.

## CLI-7: setting list, setting audit, help --json, agent check

- `commline setting list [--json]` lists every key of the settings catalog with its type, unit, default, range or
  values and scopes, and the value that applies to the caller with where it comes from (`principal`, `family`,
  `global` or `default`). It uses the same rule as `setting get`, so the two never disagree. A principal sees only
  what applies to itself; the owner also gets every stored value of every scope with its subject. The observer
  is refused, as for `setting get`. Wire: the operation `setting.list`, with no arguments. Document:
  [the settings list document](settings.md#the-settings-list-document).
- `commline setting audit [--key <setting>] [--after <cursor>] [--limit <n>] [--all]` prints the trail of changes
  of settings, oldest first, paged like `activity` and followed with `--all` like `inbox --all`. Owner only. Wire:
  the operation `setting.audit`. Document: [the settings audit document](settings.md#the-settings-audit-document).
- `commline help --json`, `commline --help --json`, `commline <command> --help --json` and
  `commline help <command> --json` print the command catalog as one document: every command with its audience,
  the token it needs, its options and the document it prints, the global options and the table of exit statuses.
  Nothing is read or connected. Up to 0.1 a `--json` beside `--help` was ignored and the text was printed; since
  this release it prints the document. Document: [the help document](help-document.md).
- `commline agent check --store <folder> --token-file <agent token file> [--client claude-code] [--home <folder>]
  [--json]` compares the instruction file and the mail command of one agent with what the current templates
  produce and reports `same`, `differs` (with the line of the first difference), `missing` or `unreadable` for
  each. It is read-only: it writes no file, does not touch the manifest, follows no link, prints no content of a
  file, and asks the service only `whoami`. New exit status 12 (`files_differ`) when a file is not `same`; the
  report is on standard output and standard error is empty, as for the timeout of `wait`. Document:
  [the agent check document](agents.md#the-agent-check-document).

Contracts added in CLI-7: the wire operations `setting.list` and `setting.audit` (the operation lists of
`whoami` gain them), the commands `setting list`, `setting audit` and `agent check`, the form `--json` of `help`,
four documents (version 1), and the exit status 12. Unchanged: the schema, every other operation, document and
text, the instruction and command file templates, and the exit statuses 0 to 11.

## Corrections before the release

- A Mail-Id belongs to its sender. Where several senders used one, an item is shown and typed as
  `<mail-id>@<sender>`; a bare Mail-Id that fits several unhandled items is refused (`ambiguous_key`). The ledger
  records the sender; older records count for every sender.
- A change of the master file is compared, written and undone under one lock; it is not undone over a later
  writer's change (`superseded`), and never over a master that cannot be read (`not_undone`). `mail-retire` repeats its checks after the confirmation.
- While the settings script fails, `send` and `resend` refuse cached settings that are older than the master file
  or name a retired family (`stale_settings`).
- A failed or cut append never counts as delivered. The checks of the switch tools acknowledge nothing and create
  no lock file.
- Settings are used only when they name the agent of `--as`; a state folder chosen by option keeps one cache per
  agent. A state folder that is a link or writable by others is refused (`state_dir_untrusted`).
- Created files get their mode whatever the umask is. The service refuses a lock path that is a link, a pipe or a
  second name of another file.
- Roles and tags that would break a mailbox header are refused. View scripts read only a master they can trust:
  run `mail-settings generate` again after the upgrade.
- Long commline answers are read whole, and a cut one is reported as cut. `mail-status` reports the ledger of
  every agent and events with impossible times; unexaminable paths and pipes are failures, not empty files.
- The follow-up to these: a master that cannot be read is not restored over (`not_undone`); a role or tag is checked
  character by character, and one that would join the header's delimiters is refused; a created file has its mode
  before it has its name; `commline-service` says in words why it cannot start; `mail-status` names a corrupt
  ledger once; a send into a mailbox that was replaced meanwhile fails and says to send again.

## The mail programs and the switch kit

New in this release, built from the same package; `commline install` does not install them.

- `agent-mail` is one set of mail operations for an agent (status, inbox, read, send, acknowledge, resend, wait)
  over a Markdown mailbox file, commline, or both, as that agent's settings say. See
  [its interface](agent-mail/interface.md), [configuration](agent-mail/configuration.md) and
  [formats](agent-mail/formats.md).
- The switch kit (`mail-settings`, `mail-flip`, `mail-status`, `mail-retire`) keeps the settings of every agent in
  one master file and changes which channel carries an agent's mail, with checks and a log. See
  [the kit](agent-mail/kit.md).

## The kit never hides a failure

What cannot be read is now said and is never taken for "nothing": an agent's settings view, outbox records, ledger,
event log, outbox folder and the master file are reported as degraded or refuse the operation; the reason of a
failed step is kept; a JSON document that cannot be encoded and a question that cannot be shown are failures; the
change of the master file is compared and written under a lock. The statuses are in
[the kit](agent-mail/kit.md#exit-statuses).

## Roles are labels

- A principal's role is an optional free label. It gives no right to send or to read. `--role` of
  `commline principal create` and `commline agent add` is optional; `principal create` accepts any label; without
  one the JSON documents show `"role": null`, `whoami` prints no `role:` line and the list of principals leaves
  the column empty.
- What a head could read because it was a head is now a read grant of that principal on its family. Schema version
  10 creates one for every principal with the role `head`, disabled ones included, and keeps the role as its label.
  `commline grant list` shows them and `commline grant revoke` removes one.
- `commline family migrate` needs no lead: a plan lists one agent or more, `role` is optional, and
  `"reads_family": true` creates the grant. The proof is a ring in plan order, with the step names
  `agents send to the next` and `agents read and acknowledge`; the report lists the agents in plan order. A plan
  that labels an agent `head` without saying `reads_family` is refused. See [the command](cli.md#family-migrate).
- The public type `RoleKind` of `CommunicationLineDomain` is gone.

## Known limits of 0.2.0

- A message sent on both channels whose sender is not among the reader's peers stays two items, one per channel.
- While the settings are stale (`stale_settings`), an agent with a file mailbox cannot `resend` a message either,
  also one whose first route was commline only.
- The basic mode has no separation between agents of one account (see [install](install.md#trust-in-this-release)).

- A `family migrate` that is stopped from outside undoes nothing: principals and read grants stay. Disabling a
  principal does not revoke its grants; see [the clean-up](migration.md#when-a-run-is-interrupted).

## Not in this release

These come later: a setup that agents lead, waking an idle agent, an install of the mail programs alone, and the
replacement of a mail installation made by hand while it is in use.
