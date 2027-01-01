# The switch kit

Four tools change what an agent's mail does and report how it stands: `mail-settings`,
`mail-flip`, `mail-status` and `mail-retire`. They change the master file of the settings folder.
Besides it they write the view scripts, the log and the history, and `add-agent --create-mailbox`
makes an empty mailbox. To report on mail they read, the way the facade reads it:

- commline: `principal list --family F --json` with the family's observer token, and `inbox` with
  the token file of each agent of the family (the path comes from the master; the kit passes it
  to commline and never reads, prints or logs the token). The kit never runs `acknowledge`,
  `read`, `send` or any command that changes the store.
- the file mailbox of each agent, read only, and the agent's state folder (ledger, outbox,
  events), read only. A mailbox that does not exist counts as unreadable, as for the facade.

This page is the contract of the master file, the view scripts, the log and the documents the
tools print.

## Exit statuses

Every tool uses the same statuses, on [the exit codes page](../exit-codes.md#mail-settings-mail-flip-mail-status-mail-retire). They are not the facade's: the facade's `3` means "delivered,
but not on every channel of the route" and its `6` is a different fault; the kit's `3` means
"refused, nothing changed". The `3` also covers no terminal, a declined question and a question that could not be
shown; the `1` also covers a JSON document that cannot be encoded (`encode_failed`).

With `--json` a failure is `{"error":{"code":...,"message":...}}` on standard error and nothing
on standard output. A refusal that is an outcome prints its document on standard output.

## The settings folder

`~/.config/agent-mail/`, or the folder of `--settings-dir`, or `AGENT_MAIL_SETTINGS_DIR`. It holds:

| Path | What it is |
|---|---|
| `agents_settings.json` | The master file (below). Mode 0600, owned by the caller |
| `agents_settings_<name>.sh` | One view script per agent, written by `mail-settings generate` |
| `history/agents_settings.<ms>.<sha8>.json` | Every previous version of the master. Nothing in it is ever deleted or renamed by the kit. The folder is owner-only (an existing folder with wider rights is tightened to 0700) and must not be a link or belong to someone else (`history_failed`) |
| `flips.log`, `flips.lock` | The log of changes (below) and its lock |
| `master.lock` | Held while a change compares the master with the version it was based on and writes it, so that two tools cannot both win (`master_changed` for the second; `master_locked` when the lock cannot be taken within 5 s) |

## The master file

Version 1. Fields this version does not know are kept when a tool edits the file. A symlink as the file is
refused.

```json
{
  "version": 1,
  "families": {
    "demo": {
      "observer_token_file": "/example/tokens/observer.token",
      "quiet_window_s": 600,
      "retired": false
    }
  },
  "agents": {
    "alice": {
      "family": "demo",
      "mode": "file",
      "state_dir": "/example/state/alice",
      "file": {
        "format": "markdown-headers",
        "arrow": "->",
        "mailbox": "/example/box/MAILBOX.md",
        "role": "ALPHA",
        "seen": "/example/box/ALPHA.seen",
        "lock": "/example/box/append.lock"
      },
      "commline": {
        "binary": "/example/bin/commline",
        "store": "/example/store",
        "principal_id": "pid-alice",
        "token_file": "/example/tokens/pid-alice.token"
      }
    },
    "bob": {
      "family": "demo",
      "mode": "dual",
      "state_dir": "/example/state/bob",
      "file": {
        "format": "markdown-headers",
        "arrow": "->",
        "mailbox": "/example/box/MAILBOX.md",
        "role": "BETA",
        "seen": "/example/box/BETA.seen",
        "lock": "/example/box/append.lock"
      },
      "commline": {
        "binary": "/example/bin/commline",
        "store": "/example/store",
        "principal_id": "pid-bob",
        "token_file": "/example/tokens/pid-bob.token"
      },
      "facade": { "reference_ms": 1000, "verified_ms": 2000 }
    }
  }
}
```

Family fields: `observer_token_file` (absolute path, optional), `quiet_window_s` (whole seconds, at most one year, default
600), `retired` (boolean, default false). Agent fields: `family` (listed), `mode` (`file`, `dual`
or `commline`), `state_dir` (absolute), `file`, `commline`, `facade`, `contacts`. A mode that uses a channel
needs that channel; an agent of a retired family has no `file`. Two agents of a family never share
a `file.role`, and no two agents share a `commline.principal_id`. An agent's name is made of
letters, digits, `.`, `_` and `-`, and does not start with a dot, because it names a script.

An agent's address book is derived: the other agents of its family and its contacts, ordered by family and then by
name. Every peer is printed with its family.

## The address book across families

`contacts` is an optional list of agent names, at most 64, on an agent of the master file. Each name must be an
agent of the file, of another family than the agent, listed once, and it must have a `commline` channel: a contact
shares no mailbox file with the agent, so it is reached through commline whatever mode it receives on, and its peer
entry says `commline` and carries no `role`: a role names a peer in the mailbox of one family, and a contact is in none
of the agent's. An agent that lists contacts must have a `commline` channel itself. The document is refused as a whole
when one of these rules fails.

A contact is one way. `alice` listing `ann` lets alice write to ann; ann answers only when ann lists alice too.

The facade writes to the peers of its own family and to the contacts of the agent; any other name is refused. The
rule of the service below it does not change: it stays family-wide, so a contact of another family receives mail
only when an owner rule lets the family of the sender write to that family (`commline rule add`). Without it the
service refuses the mail and the facade reports the refusal. The refused mail is never written to the mailbox of the sender's own family. When the settings script fails, a send to a contact is refused with `stale_settings`, because the cached contact list may name a contact the owner has since removed.

`agent-mail send --to` takes a bare name when exactly one peer has it, and `family/name` always. A bare name that two
peers have is a usage error (exit 2) that lists the `family/name` forms. An agent name never holds a `/`. Delivery
goes by principal id, never by the name.

A mail from an agent that is not in the reader's address book shows that agent by its principal id.

`mail-settings contact add <agent> <target>` and `mail-settings contact remove <agent> <target>` write the list; they
need a terminal, like the other tools that change the master file. The result is parsed again before it is written,
the view script of the agent is read back, and the change is undone when the script does not show it. `add` says
when the target does not list the agent yet, because an answer needs the other direction too; there is no option
that writes both.

## The view scripts

`mail-settings generate` writes one `agents_settings_<name>.sh` per agent, mode 0700. The scripts
are identical except for one line that names the agent. Each call reads the master with
`/usr/bin/osascript -l JavaScript`, prints the agent's own settings document (see
[configuration.md](configuration.md)) and nothing else, and needs only `PATH=/usr/bin:/bin`: no
`HOME`, no GUI session. It reads the master only when that is a regular file of the caller, no
link, writable by nobody else; scripts written by an earlier release do not ask this, so run
`mail-settings generate` again after an upgrade. On any fault it prints nothing and exits non-zero, so the facade routes
`file` and uses its cache. The scripts never call commline.

## The facade marker

A flip to `dual` or `commline` is refused until the facade has been seen running for that agent.

1. `mail-settings mark-facade <agent> --begin` (needs a terminal) records `facade.reference_ms` and
   removes `verified_ms`.
2. The agent runs `agent-mail --as <agent> status` through its view script. The facade writes a
   `status_run` event with `source=script` into `<state_dir>/events.jsonl`.
3. `mail-settings mark-facade <agent>` (needs a terminal) finds a `status_run` event with
   `source=script` and `at_ms` later than `reference_ms`, asks `[y/N]`, and sets `verified_ms`.

An event older than the reference does not count.

## mail-flip

```
mail-flip <agent> <file|dual|commline> [--json] [--settings-dir <dir>] [--channel-timeout <s>]
```

Needs a terminal, otherwise refuses with `no_terminal`. A flip to `file` has no checks and never
calls commline. A flip to `dual` or `commline` checks, in this order and stopping at the first
failure: `commline_entry_missing`, `facade_marker_missing`, `token_file_missing`,
`token_file_mode` (a regular file, owned by the caller, exactly 0600), `observer_token_missing`,
`principal_unknown`, `principal_disabled`; it then shows the unhandled counts and asks `[y/N]`
(`declined` is a refusal). A family that is retired accepts only `commline`
(`family_retired`); a flip to a mode that needs a channel the agent does not have is refused
(`file_channel_missing`) before anything is asked. The master must be owned by the caller and not
writable by others (`master_untrusted`), and a master that changed while the tool worked is never
overwritten (`master_changed`). The comparison and the write happen under `master.lock`, and so does
the undo of a failed change. When another writer changed the master after this change, the change is
not undone and the tool fails with `superseded`: check the current master. A master that cannot be read after
the change (gone, unreadable or replaced by a link) is not restored over either; the tool fails with `not_undone`. If the change took effect but `flips.log` cannot be written, the
tool still exits 0 and prints a warning on standard error. After the write the tool reads the agent's own view script back; a mismatch
restores the previous master (the rejected bytes stay as `.rejected.json`) and exits 1.

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | `1` |
| `agent` | string | The agent |
| `from` | string | The mode before |
| `to` | string | The mode asked for |
| `result` | string | `flipped`, `unchanged` or `refused` |
| `refusal` | object or null | `code` and `message` when refused |
| `unhandled` | object | `file` and `commline`: counts of unhandled items, or null when unknown |
| `readback` | object or null | `mode` as the view script printed it |
| `master_sha256` | string or null | Hash of the master after the change, or `unreadable` |

## mail-settings mark-facade

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | `1` |
| `agent` | string | The agent |
| `result` | string | `begun`, `verified` or `refused` |
| `refusal` | object or null | `code` and `message` when refused |
| `reference_ms` | integer or null | The recorded reference instant |
| `verified_ms` | integer or null | The instant the proof was accepted |

## mail-settings init

```
mail-settings init [--json] [--settings-dir <dir>]
```

Writes a master file with no family and no agent, mode 0600, in a folder it makes with mode 0700
when the folder is not there. It asks nothing. A master that is there is left as it is (`exists`).
Refusals: `master_invalid` (the file there is not a master) and `master_untrusted` (the file or
the folder does not pass the checks of the facade). The rights of an existing folder are not
changed.

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | `1` |
| `master` | string | The path of the master file |
| `result` | string | `created`, `exists` or `refused` |
| `refusal` | object or null | `code` and `message` when refused |

## mail-settings add-agent

```
mail-settings add-agent <name> --family <family> --mailbox <path> --role <ROLE> [--arrow "->"|"→"] [--create-mailbox]
mail-settings add-agent <name> --family <family> --principal <id> --token-file <path> [--store <dir>] [--binary <path>]
```

Both forms take `[--state-dir <dir>] [--observer-token-file <path>] [--dry-run] [--json]`. It adds
one agent and writes its view script; no other agent and no mail is changed. It shows what it
would write, with every value it records, and asks `[y/N]`. `--dry-run` writes nothing and needs no terminal. Paths are
absolute. The state folder defaults to `~/.local/state/agent-mail/<name>`.

A file agent takes the lock and the arrow of the agents already on the mailbox; its cursor is
`<ROLE>.seen` beside the mailbox and is not created, so entries already there show as unhandled.
The mailbox is never opened for writing.

A commline agent is made of a principal and a token file that exist already (`commline agent
add`). The kit holds no owner token and never reads a token. The program and the token file are
checked. With an observer token of the family the principal must be listed there and be enabled;
commline is asked after your answer, so the named program does not run before it, and not on a dry
run. Without an observer token the output says that the principal was not checked.

Nothing of another agent is taken: a name that differs from one only in case, a state folder, a
cursor or a token file (an observer token included) that is in use are refused, as is a view script
of that name that the kit did not write. A value with control characters is a usage error.

The observer token is issued by you (`commline observer issue`); `--observer-token-file` records
its path for a family that has none. A family of file agents without one cannot flip to commline
until one is added.

The same name with the same values is `unchanged`. Refusals: `agent_exists`, `agent_invalid`,
`mailbox_missing`, `mailbox_unusable`, `mailbox_of_another_family`, `role_taken`,
`state_dir_taken`, `token_file_taken`, `script_exists`,
`binary_untrusted`, `token_file_missing`, `token_file_mode`, `principal_unknown`,
`principal_disabled`, `commline_unreadable`, `observer_token_differs`, `unexpected_change`,
`no_terminal`, `declined`, and the codes of a change of the master.

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | `1` |
| `agent` | string | The agent |
| `family` | string | Its family |
| `mode` | string | `file` or `commline` |
| `result` | string | `added`, `unchanged`, `would_add` or `refused` |
| `written` | array | The paths written, or that would be written |
| `refusal` | object or null | `code` and `message` when refused |

## mail-settings apply

```
mail-settings apply --plan <file> --plan-sha256 <hash> [--bind <name>=<principal-id>]... [--json]
```

Runs the mail steps of a plan of [`commline setup plan`](../setup.md) on one question. It takes only the file whose
bytes hash to `--plan-sha256`, and from it only `init` and `add-agent` with the options setup writes, for the settings
folder in use. Any other step, option or listed file is refused (`plan_invalid`), as is a file that changed since the
plan was made (`file_changed`). Each agent is rehearsed first where its mailbox is there, so that a refusal comes before
the question. The question names, for each agent, its mailbox, its role and who else reads that file, read from the
master.

An agent on commline is written in a plan with placeholders, because its principal is made only when the plan is run.
`--bind <name>=<principal-id>` names it, once for each such agent; the token file is `<store>/agents/<id>.token`. A plan
that writes a principal or a token file itself, a missing binding and a binding the plan has no agent for are refused.
`commline setup apply` passes these.

A plan of `setup undo` holds `remove-agent` steps instead, with the principal or the mailbox and role that the run gave the
agent; a plan that both adds and removes is refused. An agent goes only while the master still holds it that way. One that
changed since, has mail waiting or is listed as a contact is kept and named (`changed`, `mail_waiting`,
`listed_as_contact`, `mail_unknown`); one that is already gone counts as done. It asks once, and mailboxes and mail stay.
With `--json`: `removed`, `unchanged` and `kept` (`name`, `code`).

An agent that is already there as planned is left alone, so a second run finishes an interrupted one.

Exit 0 when done or nothing is left to do, 3 when refused and nothing was changed, 1 when an agent failed after the
question. `--json` prints `added`, `unchanged` and, on a failure, `failed` with its `name` and `code`.

## mail-settings remove-agent

```
mail-settings remove-agent <name> [--abandon-mail] [--dry-run] [--json]
```

Takes one agent out of the master and deletes its view script when the script is byte for byte
the generated one. Its mailbox, cursor, state folder, token file and principal are left, and
named in the output; the family stays. It asks `[y/N]`.

Mail that is waiting keeps the agent (`mail_waiting`), and so does mail that cannot be counted
(`mail_unknown`). `--abandon-mail` lifts these two only, and then the confirmation is the typed
name of the agent. No mail is acknowledged. The count runs again after the answer. Other
refusals: `unknown_agent`, `listed_as_contact`, `unexpected_change`, `no_terminal`, `declined`.

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | `1` |
| `agent` | string | The agent |
| `family` | string | Its family; empty for an unknown agent |
| `result` | string | `removed`, `would_remove` or `refused` |
| `waiting` | object or null | `file` and `commline`: counts, or null when unknown |
| `left` | array | The paths that stay |
| `refusal` | object or null | `code` and `message` when refused |

## mail-settings contact

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | `1` |
| `agent` | string | The agent whose contacts changed |
| `target` | string | The contact |
| `result` | string | `added`, `removed` or `refused` |
| `refusal` | object or null | `code` and `message` when refused: `no_terminal`, `contact_refused` |
| `reciprocal` | boolean or null | Whether the target lists the agent too |

## mail-status

```
mail-status [<family>] [--json] [--settings-dir <dir>] [--channel-timeout <s>]
```

Exit 4 when anything is degraded or a finding was made. Findings are `missing_commline_copy` (a
`route=dual` file entry whose recipient has neither a waiting commline copy nor a handled record)
and `missing_file_copy` (a commline item with no file entry whose sender's outbox says dual). An
unreachable commline degrades its agents and produces no findings. An agent whose settings view
cannot be made or parsed is degraded with the reason (`settings: ...`), and a sender's outbox
record that exists but cannot be read is degraded with its mail id (`outbox record <id>: ...`);
an absent record is not a failure. A recipient's ledger that cannot be read degrades the agent
(`ledger: ...`) and no `missing_commline_copy` is claimed for it. An event log that exists but
cannot be read degrades the agent (`events: ...`), as does an event whose time cannot be compared
with now; an absent log is an empty one. Every agent's ledger is checked, a file-only agent's too. In the agent rows too, an agent whose settings view cannot be
made is degraded (`settings: ...`, no channel) and the remarks of a channel are appended to its
degraded reason.

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | `1` |
| `agents` | array | One row per agent (below) |
| `findings` | array | `kind`, `mail_id`, `agent`, `detail` |
| `degraded` | array | `agent`, `channel`, `reason`: what could not be read |

A row of `agents`:

| Field | Type | Meaning |
|---|---|---|
| `name` | string | The agent |
| `family` | string | Its family |
| `mode` | string | `file`, `dual` or `commline` |
| `facade` | object | `state` (`none`, `marking`, `verified`), `reference_ms`, `verified_ms` |
| `channels` | array | `id`, `health` (`ok` or `degraded`), `detail`, `unhandled` |
| `waiter` | object | `running` |
| `commline` | object or null | `pending`, `enabled`, `listening_since_ms` from the directory |
| `events` | object | `last_hour` (counts by kind), `last_wake_channel_failure_ms`, `last_settings_fallback_ms` |
| `reach` | object | `state` (`wakes`, `turn_end`, `notify` or `none`) and `reason` (a sentence when `state` is `none`, else null): how mail reaches the agent. `notify` means only that `mail-wake` is alive, sees the agent, has not paused it, and nothing else delivers the mail |
| `start` | object or null | `state` (`ready`, `held`, `off` or `unknown`) and `reason` (string or null): whether the program that wakes sessions is about to wake one of this agent, as `commline autostart state` says. `null` without a commline channel; `unknown` when commline cannot say |

## mail-retire

```
mail-retire <family> [--json] [--settings-dir <dir>] [--channel-timeout <s>]
```

Needs a terminal. Lists every failing check at once: `not_on_commline`, `unhandled_file_entry`,
`file_unreadable`, `unacknowledged_copy`, `commline_unreadable`, `quiet_window` (the newest mailbox or outbox file is
younger than the family's `quiet_window_s`), `activity_unreadable` (an outbox folder or a
mailbox or outbox file exists but cannot be read; the detail names the path, and an absent
outbox is no activity), `already_retired`, `no_terminal`, `declined`. The
detail of `file_unreadable` and `commline_unreadable` ends with the remarks the channel made (for
example the unreadable path). The confirmation is the typed family name. One atomic write removes every file channel of the
family and sets `retired: true`; the read-back checks every agent's script. All checks run again
after the confirmation, so what arrived while the question was open refuses the retirement. The mailboxes and
cursors are not touched.

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | `1` |
| `family` | string | The family |
| `result` | string | `retired` or `refused` |
| `agents_changed` | array | Names of the agents whose file channel was removed |
| `refusals` | array | `code`, `agent`, `detail` of each failing check |

## flips.log

One JSON line per attempt to change anything, whether done, refused or failed. It never holds a
token, a token path or a message body.

| Field | Meaning |
|---|---|
| `v` | `1` |
| `at_ms` | When |
| `tool` | `mail-flip`, `mail-settings` or `mail-retire` |
| `agent` | The agent changed; null when not applicable |
| `family` | The family changed; null when not applicable |
| `from` | The value before |
| `to` | The value after |
| `result` | `ok`, `refused` or `failed` |
| `code` | The refusal or failure code; null when `ok` |
| `detail` | The refusal or failure text; empty when `ok` |
| `master_sha256_before` | Hash of the master before the attempt, or `unreadable` |
| `master_sha256_after` | Hash of the master after the attempt, or `unreadable` when it could not be read then |
