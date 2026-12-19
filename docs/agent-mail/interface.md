# Interface, version 1

`agent-mail --version` prints the release number and exits 0; it takes no other argument. The tools of the
switch kit answer it in the same way. `commline install` places all five programs, see
[install](../install.md#the-mail-programs).

Every operation takes the global options before its name. `--as <name>` is required.

| Option | Meaning |
|---|---|
| `--as <name>` | The agent whose mail this is |
| `--json` | Print a JSON document instead of text |
| `--settings-dir <dir>` | Folder of the settings view scripts (default `$HOME/.config/agent-mail`) |
| `--state-dir <dir>` | Bootstrap state folder (default `$HOME/.local/state/agent-mail/<name>`) |
| `--channel-timeout <seconds>` | Limit for each call to a channel (default 5) |

The environment variables `AGENT_MAIL_SETTINGS_DIR` and `AGENT_MAIL_STATE_DIR` stand in for the two
folder options; an option beats its variable, a variable beats the default.

## Exit statuses

| Status | Meaning |
|---|---|
| 0 | Done |
| 1 | Failed |
| 2 | The command line is wrong; nothing was done |
| 3 | Delivered or handled, but not on every channel it should have reached |
| 4 | A read completed from the channels that answered while another is degraded |
| 5 | `wait` ended because a channel failed |
| 6 | `wait`: another waiter of this agent is running |

These are the statuses of `agent-mail`. The tools of the switch kit use their own, in which `3`
means "refused, nothing changed": see [kit.md](kit.md#exit-statuses).

## Failures under `--json`

A failure prints one document on standard error and nothing on standard output:
`{"error":{"code":"...","message":"..."}}`. It has the one key `error`, with no `version`. The codes
are `usage`, `settings_unavailable`, `unknown_mail_id`, `outbox_unavailable`, `unknown_key`,
`ambiguous_key`, `stale_settings`, `state_dir_untrusted`, `ledger_unavailable` and `unavailable`.
The message is for a person.

| Code | Status | Meaning |
|---|---|---|
| `ambiguous_key` | 2 | Several senders have unhandled mail with this Mail-Id; type one of the `<mail-id>@<sender>` names the message lists |
| `stale_settings` | 1 | `send` of an agent with a file mailbox, or `resend` of a message whose only route is the file mailbox and whose copy is missing there, while the settings script fails and the cached settings are older than the master file or name a retired family; nothing was sent |
| `state_dir_untrusted` | 1 | `state_dir` is a link, is not a folder, is not the caller's, is writable by group or others, or lies under such a folder (see [configuration](configuration.md#trusted-files-and-folders)) |

While the settings are stale in that way, `resend` still sends the copies that do not need the file
mailbox. A copy that would be written to the file mailbox is reported as `skipped` with the reason, and
the status says that it is missing (3, or 1 when no copy is delivered).

## Order of items

`inbox` lists items in an order that acknowledgements can follow, and `wait` wakes with the first of
it. Items with a copy in the file mailbox are listed in the order of their header lines there, whatever
the header times say: the cursor moves by lines. Items that only commline holds are ordered by the time
the service received them, ties in the order the service returns them, and each takes its place before
the first file item with a later time. An item on both channels has the place of its file entry.

## Item keys

A Mail-Id belongs to its sender: two senders may use the same one, and they are two items. An item
is keyed by its Mail-Id; where one Mail-Id has several senders each key is shown as
`<mail-id>@<sender>`. `read` and `ack` take either form, and the bare Mail-Id is accepted while one
item with it is unhandled. An entry without a Mail-Id is keyed `file:<line>:<hash8>`.

## JSON documents

Every document has `"version": 1`. Fields are only added within version 1; a reader ignores fields
it does not know. An instant is an integer of milliseconds since 1970-01-01 UTC in a field ending
in `_ms`.

### send

| Field | Type | Meaning |
|---|---|---|
| `mail_id` | string | The Mail-Id of the message |
| `to` | string | The peer |
| `route` | string | The mode used to pick channels (`file`, `dual` or `commline`) |
| `outcome` | string | `delivered`, `partial` or `failed` |
| `results` | array | One object per channel tried |
| `degraded` | array | Notices, for example that the settings fell back to the cache |

`results` objects: `channel`, `role` (`route` or `failover`), `outcome` (`delivered`,
`already_there`, `failed`, `skipped`), `detail`.

### inbox

| Field | Type | Meaning |
|---|---|---|
| `items` | array | Unhandled items |
| `degraded` | array | Channels that did not answer |

`items` objects: `key`, `mail_id` (null for an entry without one), `from`, `tag`, `subject`,
`channels`, `verified`, `conflict`, `unparsed`, `received_ms`.

### read

| Field | Type | Meaning |
|---|---|---|
| `key` | string | The item key |
| `mail_id` | string or null | The Mail-Id |
| `conflict` | boolean | `true` when the copies differ |
| `copies` | array | One object per channel holding the item |
| `degraded` | array | Channels that did not answer |

`copies` objects: `channel`, `from`, `tag`, `subject`, `body`, `verified`.

### ack

| Field | Type | Meaning |
|---|---|---|
| `key` | string | The item key |
| `ledger` | string | `recorded` or `already` |
| `copies` | array | One object per channel |
| `degraded` | array | Channels that did not answer |

`copies` objects: `channel`, `outcome` (`ok` or `failed`), `detail`.

### status

| Field | Type | Meaning |
|---|---|---|
| `agent` | string | The agent |
| `family` | string | The family |
| `mode` | string | The configured mode |
| `settings` | object | `source` (`script`, `cache` or `none`) and `fallback_reason` |
| `channels` | array | One object per configured channel |
| `waiter` | object | `running` |
| `ledger` | object | `unreadable_lines` |
| `degraded` | array | Problems found |

`channels` objects: `id`, `health` (`ok` or `degraded`), `detail`, `unhandled`.

### wait

| Field | Type | Meaning |
|---|---|---|
| `outcome` | string | `mail`, `channel_failure` or `already_waiting` |
| `key` | string or null | The item key when mail arrived |
| `channel` | string or null | The failed channel for `channel_failure` |
| `detail` | string | Subject of the mail, or the reason |
| `degraded` | array | Degraded entries (below); the settings fallback notice, empty when the settings script answered |

`wait` also ends with `channel_failure` (exit 5) when a channel stays degraded in the inbox for 120
seconds; the same failure is reported once and again only after the channel has recovered.

### degraded entries

`channel` (string or null) and `reason` (string).
