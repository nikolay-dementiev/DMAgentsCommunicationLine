# The health document, version 1

`health` (wire operation `health`, command `commline health --json`) returns one document that a
program which is not an agent, such as a dashboard, can read. This page is the only list of its
fields. A test compares the document the service produces with the table below, so a field that is
removed, renamed or retyped in the code, or in this page alone, fails the build.

## Stability rule

The document has a version, the integer field `version`. This page describes version 1.

- Within version 1 fields are only added. A reader ignores a field it does not know.
- Renaming or removing a field, or changing its type or its meaning, needs version 2.
- The wire operation and the command line keep their other contracts (see [service](service.md)
  and [cli](cli.md)).

## Fields

A path with `[]` names a field of every element of an array. A type with `or null` can be `null`.
A field marked `(optional)` is absent in some documents, as the meaning says.

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | The version of this document: `1` |
| `started_at_ms` | integer | When the service started, in milliseconds since 1970-01-01 UTC |
| `pending` | array | One entry per principal with pending mail |
| `pending[].principal` | string | The id of the principal |
| `pending[].count` | integer | How many deliveries wait for it |
| `not_listening_with_pending` | integer | How many principals have pending mail and no `wait` parked for them |
| `not_reachable_with_pending` | integer | How many principals have pending mail and a `reach` of `none` |
| `overdue_count` | integer | All deliveries pending longer than `health.threshold` |
| `overdue` | array | The oldest `messaging.page_size` of them |
| `overdue[].message` | string | The id of the message |
| `overdue[].recipient` | string | The id of the recipient |
| `overdue[].age_seconds` | integer | Whole seconds since the message was sent |
| `storage` | object | The database against its budget |
| `storage.used_bytes` | integer | Pages in use, not the free ones |
| `storage.budget_bytes` | integer | `storage.budget` |
| `storage.warning_percent` | integer | From this share of the budget on, `storage_budget` is a warning |
| `storage.refusal_percent` | integer | From this share of the budget on, `send` is refused with `storage_full` |
| `principals` | array | Every principal (with `--family`, those of that family), sorted by family, role and name, as `principal.list` shows them |
| `principals[].id` | string | The id of the principal |
| `principals[].family` | string | Its family |
| `principals[].role` | string or null | A free label that gives no right |
| `principals[].name` | string | Its display name |
| `principals[].enabled` | bool | Whether the principal may use its credentials |
| `principals[].pending` | integer | Deliveries to it that nobody has acknowledged |
| `principals[].listening_since_ms` | integer or null | When its oldest parked `wait` started, in milliseconds since 1970-01-01 UTC; `null` when none is parked. The state lives in the memory of the service |
| `principals[].watched_since_ms` | integer or null | Since when a watch (`wait` with `watch`) is parked for it; `null` when none is. A watch is not listening |
| `principals[].reach` | string | How new mail reaches the agent now, see [Reach](#reach) |
| `principals[].session` | object or null | The client session it last reported; `null` when it reported none |
| `principals[].session.client` | string | The name of the client |
| `principals[].session.session_id` | string or null | The id the client gave the session. Only the owner sees it: `null` for the observer |
| `principals[].session.state` | string | `open` while the process of the session runs, `ended` otherwise |
| `principals[].session.turn` | string | `busy` or `idle`, as last reported |
| `principals[].session.reported_at_ms` | integer | When the service got the last report, in milliseconds since 1970-01-01 UTC |
| `warnings` | array | The current warnings, which clear by themselves when the state does |
| `warnings[]` | string (optional) | `storage_budget`, `storage_full` or `cleanup_not_recorded`; present when there is a warning |
| `last_cleanup` | object or null | The last cleanup run since the service started; `null` before the first |
| `last_cleanup.at_ms` | integer | When it ran, in milliseconds since 1970-01-01 UTC |
| `last_cleanup.ok` | bool | Whether it completed |
| `last_cleanup.deliveries` | integer (optional) | Rows deleted; present when `ok` |
| `last_cleanup.messages` | integer (optional) | Rows deleted; present when `ok` |
| `last_cleanup.activity` | integer (optional) | Rows deleted; present when `ok` |

## Reach

The first line that holds. The set may grow in a later release, so a reader accepts a value it does not know.

| Value | When |
|---|---|
| wakes | A `wait` is parked: new mail starts a turn now |
| turn_end | An open session whose client has a stop hook is mid-turn: mail is shown when the turn ends |
| notify | Nothing delivers it by itself and the session asked for the person to be told |
| none | Nothing reaches the agent, or the principal is disabled |

`notify` says what the session asked for, also after the session ended; this release has no program that sends
the notification. A principal with that reach is not counted in `not_reachable_with_pending`. A `busy` turn is
taken as last reported, however old, while the process of the session runs.

`mail-hook` reports `turn_end` for a session of Claude Code or Codex whose agent has a `commline` channel: busy
from a prompt to the end of the turn, idle at session start and after a stop, ended when the session ends (see
[mail-hook](agent-mail/hooks.md#what-is-reported-and-to-whom)). Qwen Code and Copilot CLI have the mail check at the
end of a turn but report nothing, because their process cannot be identified, so their sessions show `none`.

A client that reports the coverage `wakes` is not reached that way unless a `wait` is parked. A session is `ended`
once its process is gone or its process id belongs to another process; reading the document changes nothing in
the database.

## Example

```json
{
  "version": 1,
  "started_at_ms": 1800000000000,
  "pending": [{"principal": "7f0c2d5e", "count": 1}],
  "not_listening_with_pending": 1,
  "not_reachable_with_pending": 1,
  "overdue_count": 1,
  "overdue": [{"message": "b3a41c0d", "recipient": "7f0c2d5e", "age_seconds": 1860}],
  "storage": {"used_bytes": 163840, "budget_bytes": 5000000000, "warning_percent": 80, "refusal_percent": 95},
  "principals": [
    {"id": "7f0c2d5e", "family": "ops", "role": "agent", "name": "worker", "enabled": true, "pending": 1, "listening_since_ms": null, "watched_since_ms": null, "reach": "none", "session": null}
  ],
  "warnings": [],
  "last_cleanup": {"at_ms": 1800000000000, "ok": true, "deliveries": 0, "messages": 0, "activity": 0}
}
```

## When the service is not there

With no service listening, `commline health --json` returns at once, without retrying, with exit
status 3 and an error document on standard error:

```json
{"error": {"code": "service_unreachable", "message": "the service is not reachable: ..."}}
```

`service_unreachable` is a code of the command line, not of the wire: the service sends no answer
in that case.
