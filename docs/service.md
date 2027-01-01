# Service and socket protocol

Status: settled as of the v0.2 release. The names `commline-service` and `commline` are working names.

One service process, running as the owner's user, is the only opener of the database. Agents and the
owner reach it through a Unix-domain socket, usually with the `commline` command ([CLI](cli.md)).

## The process

```
commline-service <store-folder>
```

| Exit status | Meaning |
|---|---|
| 0 | Stopped cleanly after SIGTERM or SIGINT |
| 1 | Could not start (the reason is on standard error) |
| 2 | Usage error |
| 3 | Another instance is already running on this store |

Inside the store folder (created with mode 0700 when missing, refused when it is open to others):

| File | Mode | Purpose |
|---|---|---|
| `commline.sqlite` (+ `-wal`, `-shm`) | 0600 | The database |
| `commline.lock` | 0600 | Exclusive `flock`, held for the life of the process. Anything else at that path (a link, a pipe, a file with a second name) stops the start |
| `commline.sock` | 0600 | The listening socket |

- **One instance.** The lock is taken before the database is opened. A second instance exits with
  status 3 while the first holds it. The system releases the lock when the process dies, so a crashed
  instance never blocks a new one.
- **Stale socket.** After the lock is held, a socket file left by a dead instance is removed. Anything
  else at that path (a regular file, a socket of another user) stops the start.
- **Peer check.** Every accepted connection is checked with `getpeereid`. A peer whose effective user ID
  differs from the service's own is closed without an answer. The folder mode and the socket mode are
  the first barrier; this check is the second.
- **Stop.** SIGTERM or SIGINT stops accepting, removes the socket and answers every parked `wait` as
  timed out (outcome `timeout`). Requests that are running get up to two seconds to finish; the
  connections still open after that are shut down. Then the database is closed (the write-ahead log
  is folded into the database file) and the lock is released. The process exits only after all of
  this.
- **Path length.** A Unix-domain socket path is limited to 103 bytes on macOS; a longer store folder
  path cannot be used.
- **No network.** The service listens on the local socket only.

## Frames

One request frame and one response frame per connection; the service closes the connection after its
answer. A connection that sends no complete request within 10 seconds is dropped.

```
frame   = length payload
length  = 4 bytes, big endian, the size of payload (1 .. service.frame_max)
payload = one JSON document, UTF-8
```

A request or response nested deeper than 32 levels of arrays and objects is `bad_request`; this is
checked before decoding, so a frame of brackets cannot exhaust the stack of a connection thread.

A length above `service.frame_max` (default 2097152, read once at start; see [settings](settings.md)) is
answered with `frame_too_large` after the four length bytes, before any payload byte is read, and the
connection is closed. A frame of length zero or a frame that is not a request is `bad_request`.

## Request

```json
{"token": "<43 characters>", "op": "send", "args": {"to": ["<principal id>"], "subject": "s", "body": "b"}}
```

- `token`: the credential of the caller. It is read from this field and from nowhere else. An
  `args.token` is ignored. A missing token is `token_required`; a malformed one is `unknown_token`.
- `op`: the operation name. An unknown name is `bad_request`.
- `args`: the arguments; absent means none. Values are strings, integers (no fractions), booleans,
  null, arrays and objects.

## Response

```json
{"ok": true, "result": {...}}
{"ok": false, "error": {"code": "recipient_refused", "message": "..."}}
```

`ok` is true with a `result` and no `error`, or false with an `error` and no `result`. Anything else is
not a response. Messages are for people; scripts test `code`.

## Operations

Instants are whole milliseconds since 1970. "Owner" means the owner token is required (`owner_required`
otherwise). "Any" means a principal token; the owner token is refused by the message operations.
"Owner or observer" means the owner token or the read-only observer token (see [access](access.md)); an
observer is refused every operation that is not marked so, with a permission error (`owner_required` or
`agent_required`). The starter token is refused everything but `whoami` and the three `start.` operations marked `starter` below, in
the same way.

| `op` | Who | Arguments | Result |
|---|---|---|---|
| `send` | any | `to` list of principal ids, `subject`, `body`, `mail_id` optional: a UUID, `null` counts as missing | `version`, `id`, `mail_id`: the [send document](agent-documents.md) |
| `inbox` | any | `after` optional cursor | `version`, `entries` (list of `id`, `mail_id`, `sender`, `subject`, `created_at_ms`), `next` (cursor or null): the [inbox document](agent-documents.md) |
| `read` | any | `id` | `version`, `id`, `mail_id`, `sender`, `family`, `recipients`, `subject`, `body`, `created_at_ms`: the [read document](agent-documents.md) |
| `acknowledge` | any | `id` | empty |
| `wait` | any | `timeout` optional, seconds, at least 0 | `version`, `outcome` (`mail` or `timeout`): the [wait document](agent-documents.md) |
| `events` | any principal | `after` optional, at least 0; `wait` optional, seconds, at least 0, at most 60; `run` optional, 1 to 64 of `A-Za-z0-9_-`; `end` optional, bool | `version`, `events` (the lines of [events](events.md) without `version`), `through` (every position up to it was looked at) and `head` (the highest position). A request with `wait` needs `run`. A request that names a `run` takes or renews the place of that run, also without `wait`, and is refused with `too_many_followers` when there is none; if the first request of a run fails, the run holds no place. It may park like `wait`, so it holds no transaction |
| `presence.report` | any | `client` (1 to 40 of `a-z`, `0-9`, hyphen), `coverage` (`wakes`, `turn_end`, `none`), `session_id` (1 to 200 bytes, no control, format or line separator characters), `state` (`open`, `ended`), `turn` (`busy`, `idle`), `client_pid` (required when `open`) | empty. Writes the row of the token's principal; an argument `principal` is `bad_request`. `client_pid` must be a running process of the service's user, and the service reads its start time itself. Recorded in the activity log with no targets. An `ended` report of another `session_id` than the stored `open` one is accepted and not stored |
| `whoami` | any token | none | The [whoami document](agent-documents.md#whoami): the kind of the caller, its identity, pending count, listening state and rights. A principal's token, the owner's, the observer's and the starter's are all accepted. Recorded in the activity log with no targets. It is the one operation `commline agent check` calls |
| `owner.credential` | none or owner | none | `token`. Without a token it issues the first owner credential; with the current owner token it replaces it |
| `principal.create` | owner | `family`, `name`, `role` optional (a free label) | `id`, `family`, `role`, `name`, `enabled` |
| `principal.list` | owner or observer | `family` optional | `principals` (list of `id`, `family`, `role` (string or `null`), `name`, `enabled`, `pending`, `listening_since_ms`, which is `null` when no `wait` of the principal is parked, `reach` and `session`: see [health](health.md)). Sorted by family, role, name. `unknown_family` when `family` has no principal |
| `principal.disable` | owner | `principal` | empty |
| `principal.enable` | owner | `principal` | empty. A no-op for an enabled principal; a disabled one needs a new credential |
| `credential.issue` | owner | `principal` | `token` (shown once) |
| `grant.add` | owner | `reader_kind` (`principal`/`family`), `reader`, `target_kind` (`principal`/`family`/`global`), `target` (not for `global`), `expires_at_ms` optional | `id` |
| `grant.revoke` | owner | `id` | empty |
| `grant.list` | owner | `after` optional, see [Long lists](#long-lists) | `grants` (list of `id`, `reader_kind`, `reader`, `target_kind`, `target`, `expires_at_ms`, `revoked`), and `next` when `after` was given |
| `rule.add`, `rule.remove` | owner | `from`, `to` (families) | empty |
| `rule.list` | owner | `family` optional: only the rules that send from it or into it | `rules` (list of `from`, `to`) |
| `setting.get` | any, or owner | `key` | `key`, `value` (the value that applies to the caller) |
| `setting.list` | any, or owner | none | `version` (1) and `settings`, one entry per catalog key: the [settings list document](settings.md) |
| `setting.audit` | owner | `key` optional (a catalog key; `unknown_key` otherwise), `after` optional cursor (the id of the last record seen), `limit` optional, 1 to `messaging.page_size` (`invalid_page_limit` otherwise) | The [settings audit document](settings.md#the-settings-audit-document): `version` (1), `records` (list of `id`, `at_ms`, `actor`, `key`, `scope`, `subject`, `old_value`, `new_value`), `next` (cursor, or null on the last page) |
| `setting.set` | owner | `key`, `value`, `scope` optional (default `global`), `subject` for `family` and `principal` | `key` |
| `activity.list` | owner | `after` optional cursor (the id of the last record seen), `limit` optional, 1 to `messaging.page_size` | `records` (list of `id`, `at_ms`, `actor`, `operation`, `outcome`, `targets`), `next` (cursor, absent on the last page) |
| `health` | owner or observer | `family` optional: `pending`, `overdue`, `not_listening_with_pending` and `principals` keep only that family's recipients; `unknown_family` when it has no principal | The [health document](health.md), a stable contract |
| `health.cleanup` | owner | none | `deliveries`, `messages`, `activity`: how many rows the run deleted |
| `observer.issue` | owner | none | `token` (shown once). Replaces the observer token that was issued before |
| `observer.revoke` | owner | none | empty. Succeeds when no observer token exists |
| `starter.issue` | owner | none | `token` (shown once). Replaces the starter token that was issued before |
| `starter.revoke` | owner | none | empty. Succeeds when no starter token exists |
| `start.waiting` | starter | `after` optional, the `next` of the page before; `limit` optional, at most `messaging.page_size` | `agents`: `principal`, `kinds`, `count` and `oldest_at_ms` of each enabled agent with pending letters that a live start rule counts and that can still count (see [Starts](#starts)), in the order of their oldest such letter, and `next` (`null` on the last page). Never more than one frame: a page is cut and `next` leads on |
| `start.reserve` | starter | `agent`, `kind` (`wake`), `session_id` | When admitted: `start`, `letters` (how many counted), `warmth` (`warm` or `cold`) and `reserved_cents`. When not: `reason` and `retry_at_ms` (`null` when time alone does not help), and with `start_open` the `start` in the way while the starter has said nothing about it. Both are answers, not errors. See [Starts](#starts) |
| `start.report` | starter | `start`, `result` (`posted` or `not_posted`) | `start` and `result` as given. The first report about a start is taken whether it is open or ended. The same report twice changes nothing; `unknown_start`; `start_ended` for `posted` after `not_posted`; `bad_request` for `not_posted` after `posted` |
| `start.list` | owner, observer, starter | `agent` optional; `open` or `latest` optional, not both; `limit` optional, at most `messaging.page_size`; `after` optional, the `next` of the page before | `starts`, newest first: `start`, `agent`, `kind`, `warmth`, `reserved_cents`, `used_cents`, `letters` (how many counted at the reservation), `reserved_at_ms`, `posted_at_ms`, `activity_at_ms`, `ended_at_ms`, `outcome` (`null` while open or not known) and `left`, and `next` (`null` on the last page). `left` is how many letters at or under the mark of the start still wait and are covered by a live start rule, for the start with the greatest mark of its agent only, else `null`; `left_oldest_at_ms` is when the oldest of those letters was sent, `null` when there is none. `open` keeps the open starts. `latest` keeps of each agent its newest start and, when that is another one, the one with the greatest mark. Ids, counts and times; nothing about a sender, a subject or a text. Never more than one frame |
| `start_rule.add` | owner | `agent`, `kind` (`wake`), and one of `source_principal`, `source_family` | `id` of the live rule of this agent, source and kind; a new one only when there is none. A disabled agent or principal source is refused (`principal_disabled`) |
| `start_rule.remove` | owner | `id` | empty. Revoking a revoked rule changes nothing |
| `start_rule.list` | owner | `agent` optional; `after` optional, see [Long lists](#long-lists) | `rules`: `id`, `agent`, `source_kind` (`principal` or `family`), `source`, `kind`, `created_at_ms`, `revoked_at_ms` (`null` while live), and `next` when `after` was given |

`wait` blocks the connection. It returns `mail` as soon as the caller has pending mail (also mail that
was pending when it was called) and `timeout` when the time runs out. The time is capped by
`messaging.wait`; zero returns at once. Semantics of the message operations are in
[messaging](messaging.md), the rules behind `owner_required` and the grants in [access](access.md).

## Error codes

Each code belongs to one class; the CLI maps the class to its exit status.

| Code | Class | Raised when |
|---|---|---|
| `bad_request` | request | Unknown operation, missing or mistyped argument, not a request |
| `frame_too_large` | request | The frame is larger than `service.frame_max`, or one event of `events` is larger than a frame alone |
| `token_required` | authentication | The request carries no token |
| `unknown_token` | authentication | The token is not known or is malformed |
| `token_revoked` | authentication | The credential was revoked |
| `principal_disabled` | authentication | The principal is disabled |
| `owner_required` | permission | The operation needs the owner token |
| `agent_required` | permission | The operation needs a principal token |
| `starter_required` | permission | The operation needs the starter token |
| `recipient_refused` | permission | The send policy refuses a recipient |
| `unknown_principal` | not found | No such principal |
| `unknown_family` | not found | The family named in `family` has no principal |
| `unknown_recipient` | not found | A recipient does not exist |
| `message_unavailable` | not found | No such message, or it may not be read by the caller (the same answer) |
| `unknown_grant` | not found | No such grant |
| `unknown_key` | not found | No such setting |
| `invalid_name` | invalid input | A blank family or name |
| `invalid_rule` | invalid input | A blank rule or grant field |
| `invalid_page_limit`, `invalid_setting` | invalid input | A messaging limit the catalog cannot supply |
| `no_recipients`, `subject_too_large`, `body_too_large` | invalid input | The message limits of [messaging](messaging.md) |
| `too_many_recipients` | invalid input | A message with more distinct recipients than `wire.recipients` |
| `recipient_inbox_full` | request | A recipient already has `quota.messages.assigned_per_principal` pending deliveries. Nothing is stored and nothing is deleted |
| `too_many_waiters` | request | The caller or the service already has the most parked waits `limits.waits.principal` / `limits.waits.global` allow |
| `too_many_followers` | request | The caller or the service already has the most runs that follow the event stream `limits.followers.principal` / `limits.followers.global` allow |
| `too_many_connections` | request | The service has no free place for the request: the connection came after the places left to agents were taken and the request is not one an owner may make on a reserve place, or no reserve place is free (see [Connections](#connections-and-descriptors)). Nothing was done; try again shortly |
| `storage_full` | request | The database has reached `storage.refusal_percent` of `storage.budget`, so `send` is refused. Reading, acknowledging, waiting, cleanup and every owner operation keep working; cleanup frees space and the refusal ends by itself |
| `duplicate_mail_id` | invalid input | The sender already used this `mail_id` for a message that is still stored. Nothing is stored |
| `invalid_mail_id` | invalid input | `mail_id` is a string that is not a UUID in the `8-4-4-4-12` form. Nothing is stored |
| `position_unknown` | invalid input | `after` of `events` is higher than any position the store ever gave |
| `expiry_in_the_past` | invalid input | A grant that has already expired |
| `scope_not_allowed`, `subject_required`, `subject_not_allowed`, `invalid_value` | invalid input | A setting change the catalog refuses |
| `internal` | internal | Anything unexpected. The detail goes to the service's standard error, never to the caller |

## Activity log

Every request the service handles leaves one record, with one exception: a request of `events` that reads a page of the history for no run leaves none, and a run that follows leaves one record when it starts (a later request of the same run adds none). A refused `events` request is recorded like any other. Every other request leaves one record: the time from the service clock, the actor (`owner`,
`observer`, `starter`, `unauthenticated` or `principal:<id>`), the operation, the outcome (`ok` or the error code) and the ids it touched.
Refused and failed requests are recorded, and so are the owner credential bootstrap and its replacement. The record
of a request that succeeds is written in the transaction of its effect; a request that fails leaves no effect and is
recorded afterwards. A `wait` is recorded when it ends, and so is `health.cleanup`: both are recorded after their work is done, outside any transaction, so a record that cannot be written (disk full, for example) is reported on standard error and never undoes the work or the answer.

Flood control. A client that sends refused requests in a loop would otherwise fill the log. A refusal is recorded at most once per `limits.activity.refusal_window` seconds for each outcome (the error code); the first record after the window lists how many were left out as the target `suppressed:<n>`. With the window at 0 every refusal is recorded. Only refusals are throttled; a request that succeeds, and any other failure, is always recorded. A second bound is the number of rows: cleanup deletes the oldest records beyond `retention.activity.max_rows`. A token, a subject, a body or the text of an unknown
operation name is never recorded. A connection answered `too_many_connections` before its request reaches the dispatcher leaves no record, so that a flood of connections cannot fill the log. The log is append-only; only retention deletes from it. The schema is in
[schema](schema.md).

## Long lists

`grant.list` and `start_rule.list` keep revoked rows for ever, so both can outgrow one frame. A request with `after`
(0 for the first page, then the `next` of the page before) is answered page by page: the rows after that id, as many
as one frame holds, and `next`, which is `null` on the last page. A request without `after` is answered as before
0.5: the whole list and no `next`, or `frame_too_large`. A client therefore never takes a part for the whole. The
`commline` command asks page by page and shows one list. For `grant.list` a service of 0.4.0 ignores `after` and
answers the whole list; it has no `start_rule.list`.

## Starts

A start is a reservation: the service admits it, a program outside the service wakes the session. Nothing in
commline does that yet.

`start.reserve` checks and reserves in one transaction. A pending letter counts while a live start rule of the
agent covers it, its depth is known and at most `limits.starts.depth`, every one of its roots has been charged
fewer than `limits.starts.root` times, its sender is under `limits.starts.pair` for this agent, and no earlier
start of the agent has seen it. An open start refuses before anything else is looked at, except that one whose
client is gone ends first. The reasons of a refusal, in the order they are checked (the list may grow):

| `reason` | Meaning |
|---|---|
| `stopped` | The stop file is in the store folder. Nothing else is looked at and nothing is written |
| `start_open` | The agent has a start that has not ended |
| `nothing_waits` | No letter counts |
| `session_unknown` | `session_id` is not the open session the agent reported, or its client no longer runs |
| `session_busy` | The session is in a turn |
| `listening` | A `wait` of the agent is parked, so it is woken already |
| `pair_limit` | Every sender of a counting letter has used its starts of this agent in 24 hours |
| `agent_limit`, `global_limit` | The warm or cold starts of 5 hours are used up, of this agent or of all |
| `budget` | What the start would reserve does not fit the budget of 5 hours or of 7 days |

The stop file is `autostart.stop` in the store folder. While it is there, or while the service cannot tell
whether it is, every `start.reserve` is refused with `stopped`. It stays after a reboot. It does not end a start
that was admitted before, and a turn that has begun goes on in its session. Any program of the account can create
and delete it.

A refusal changes nothing but the activity log, except that an open start whose client is gone ends. An admitted
start marks all pending mail of the agent as seen. It is warm when the last turn of the session ended at most
`starts.warm_window` ago, else cold. A count or budget limit of zero admits nothing; a depth limit of zero admits
only letters written outside a start. The prices and budgets are weights for admission, not the bill of the client.

A start never ends by time alone. It ends in one of these ways:

- the first `busy` report of its session followed by an `idle` one (`turn_ended`);
- an `ended` report of its session, also a late one, or an `open` report of another session from the same process,
  for a process holds one session (`session_ended`);
- its client no longer runs, which the service sees at the next reservation, send or report of that agent
  (`process_gone`);
- `start.report` with `not_posted`.

An `ended` report of another session, and any report of another process, ends nothing. An open start blocks the
next one of its agent. A starter posts only after it has the id of a start, so an id it learns from a `start_open`
refusal and does not know was never posted: it may report it `not_posted`.

The starter alone knows whether the line was posted. Its first `posted` for an ended start is noted and the
outcome stays. Its first `not_posted` makes the outcome `not_posted`: the start costs nothing, charges no root
and the letters it saw can count again. It still counts for the count and pair limits.

The rule about an unknown id holds for one starter, which asks for one agent at a time and writes the id down
before it posts. A starter that loses the answer to `start.reserve` asks again for the agent: the refusal names
the id.

A letter written while its sender has an open start takes the roots that start has then and is one deeper than
it. A root that reaches the start later does not count for that letter.
The letters that counted for a start give it their roots, charged, and their greatest depth. A letter that arrives
while the start is open adds its roots and depth only when a live start rule of the recipient covers its sender
and the sender is not the recipient. Letters that only waited add nothing. A chain of agents that answer each
other therefore ends at the root and depth limits.

Every window runs on the wall clock read at the start of the service plus the time that really passed since,
sleep included. Setting the wall clock, forward or back, gives no room back; a correction reaches the windows at
the next start of the service.

### The runner

The runner is the part that decides when to ask for a start, in the library `CommunicationLineStart`. It asks a
*starter* whether a session is quiet and to post the line into it. The program `commline-starter` runs it with the
one starter there is, which [wakes an open session](waking.md); `autostart enable` loads it.

It looks every 15 seconds. It asks for a start when the turn of the session has been over for 120 seconds and the
oldest letter that counts has waited 60 seconds, the longest waiting agent first and never two at once. Around one
start it looks at the stop file, asks the starter once more, calls `start.reserve`, writes the id of the start to
its journal and flushes it to the disk, looks at the stop file again, posts, calls `start.report` and clears the
journal. After an interruption a start named in the journal is reported `posted`, because the line may be there,
and an open start without a word that the journal does not name is reported `not_posted`. A journal that cannot be
read may name any of them, so then they are reported `posted`. A report that does not arrive, or fails for the
moment, is repeated before anything else is started; only `unknown_start`, `start_ended` and `bad_request` end it.
A call that the service does not answer within 30 seconds counts as not arrived.
A `start.reserve` that the service answers with an error holds that one agent with the code of the error as its
reason, like a refusal that names no time, and the look goes on with the next agent.

It says one state for each agent:

| State | Meaning | Reasons |
|---|---|---|
| `ready` | The mail is being handled, or will be within minutes | |
| `held` | The person is to be told | `no_activity` (posted, no turn after 60 seconds), `unresolved` (open for 30 minutes), `not_handled` (the start ended and its letters wait), `not_posted`, `late` (mail has waited five minutes), `limit` (a pair, agent or global limit, or the budget), and every reason of a refusal or of the starter |
| `off` | No start will be made | `stopped`; an agent with nothing that counts is not listed |
| `unknown` | The service or the starter does not answer | |

A letter whose chain has used up `limits.starts.depth` or `limits.starts.root` counts for no start, so no state
speaks of it.

Its files are in the folder `start` of the store folder (mode 0700, files 0600): `lock` (one runner for a store),
`journal`, `state.json`, `consent.json`, `consent.lock`, `starter.token`, `sessions/` (one file for each session of a switched on agent) and `start.log`, which holds fixed words, agent ids and start ids only and is emptied when
it passes 1 MiB. `journal` and `state.json` are replaced in one step, no file is written through a link, and a log that has a second
name is left alone. `state.json` carries the time it was written, and a reader takes one more than 60 seconds old,
or that far ahead of its clock, as `unknown`. A look that does not reach the service writes a state that knows no
agent.

## Retention and cleanup

Cleanup runs every `cleanup.interval` seconds and when the owner sends `health.cleanup`. In one transaction it
deletes the deliveries of each message whose deliveries are all acknowledged and whose newest acknowledgement is
more than `retention.messages.live` days old (a message with a pending delivery keeps all of them), then the
messages that have no delivery left, then the ended starts that are older than 8 days, that no letter names as its
origin and that do not hold the greatest mark of their agent, and the roots nothing can reach any more, then activity older than `retention.activity.live` days and activity beyond the newest `retention.activity.max_rows` records. Pending mail is never deleted: a
trigger in the database refuses it, independently of this code. A failed scheduled run is reported on standard error
and tried again at the next interval. The service remembers the last run (time and counts, or that it failed) for the
health report; the memory lasts as long as the process. The run is committed first and recorded in the activity log afterwards; when the record cannot be written, the cleanup still counts as done and the health report says so (`cleanup_not_recorded`).

## Health report

`health` is for the owner and for the observer, and needs no agent session. Its result is the
[health document](health.md), version 1: every field, its type and the stability rule are listed there and
checked by a test. `health.threshold` applies per recipient: the principal's own value, then its family's,
then the global one. An acknowledged delivery is never overdue.

With no service listening, `commline health --json` fails at once with exit status 3 and an error document;
see [health](health.md#when-the-service-is-not-there).

## Limits

| Limit | Key | Refusal |
|---|---|---|
| Recipients per message | `wire.recipients` | `too_many_recipients` |
| Pending deliveries per recipient | `quota.messages.assigned_per_principal` | `recipient_inbox_full` |
| Runs that follow the event stream per principal and in all | `limits.followers.principal`, `limits.followers.global` | `too_many_followers`. A run holds its place until 60 seconds after its last request |
| Parked waits per principal and in all | `limits.waits.principal`, `limits.waits.global` | `too_many_waiters`. Only a wait that would park needs a place; one that finds mail at once does not |
| Open connections | `limits.connections` | `too_many_connections`. See [Connections and descriptors](#connections-and-descriptors) |
| Connections kept for the owner | `limits.connections.owner_reserve` | A connection past the places left to agents is served only for an owner request, and only while a reserve place is free; anything else gets `too_many_connections` |
| Time to send a request and to receive the answer | `service.request_deadline` | The connection is closed. It counts from the accept to the last byte of the request, so a client that trickles bytes cannot hold a thread; writing the response has the same bound, so a client that does not read cannot hold one either. A parked `wait` is not cut off: its request was complete |
| Database size | `storage.budget`, `storage.refusal_percent` | `storage_full` for `send` |
| Activity log | `retention.activity.max_rows`, `limits.activity.refusal_window` | Oldest rows are deleted by cleanup; repeated refusals are recorded once per window |
| Re-authentication of a parked `wait` | `messaging.wait_recheck` | A parked wait checks its token at least every this many seconds; a revoked or disabled token ends it with `token_revoked` or `principal_disabled` |

## Connections and descriptors

The service raises its soft limit of open files (`RLIMIT_NOFILE`) at start as far as the hard limit and the system allow (`kern.maxfilesperproc`). A connection can hold up to three descriptors (the socket and what watches it while a `wait` is parked) and the service keeps 64 for itself, so the limit in force gives at most `(limit - 64) / 3` connections. When `limits.connections` is larger than that, the service uses the smaller number and writes a line to standard error under the operation `descriptor limit`; it does not stop.

A connection past the limit is accepted only to be refused: the service reads its request and answers `too_many_connections` at once, so the client learns the reason instead of seeing a closed socket. A small number of such refusals is held at a time; beyond it the connection is closed without an answer.

Owner reserve. `limits.connections` places are shared in two parts: `limits.connections` minus `limits.connections.owner_reserve` places for any connection, and the reserve. A connection that arrives when the first part is taken is held only to read its first request, and is called unclassified until that request arrives. If the request is an owner request (not `send`, `inbox`, `read`, `acknowledge`, `wait` or `presence.report`) and a reserve place is free, it is served and the place is given back afterwards; any other request is answered `too_many_connections` at once. Idle connections therefore never hold a reserve place, because a place is taken by a request and not by a connection. The observer's `health` and `principal.list` count as owner requests here and use a reserve place for one request; an observer `wait` is answered with a refusal and never parks.

The bound for the owner. At most 16 connections are held unclassified. When a new connection arrives and all 16 are taken, the service shuts down the oldest unclassified one to make room, so a process that connects and sends nothing cannot keep the owner out: the owner's connection is admitted at once and answered within one request, after at most 0.25 s spent waiting for a closed connection to leave. A connection that sends nothing is closed after 2 seconds (or `service.request_deadline` when that is shorter). At most 32 connections past the limit are held in all; beyond that a new connection is closed without an answer. The reserve is read at start and is cut down so that at least one place is left to agents.

## Known limits

- A parked `wait` re-checks its token every `messaging.wait_recheck` seconds, not at the moment of revocation: a token revoked meanwhile ends the wait within that interval.
- While a `wait` is parked the service watches the connection. When the client disconnects (end of stream or hang-up) the wait ends at once and gives back its thread, its connection place and its waiter slot; the answer is dropped and the wait is still recorded in the activity log. A client therefore must not close its sending side after the request: it sends one request and only reads until the answer.
- Beyond a small number of connections refused at the same time the service closes the connection without an answer; the client sees it closed.
- `limits.connections.owner_reserve` is read at start; changing it needs a restart.
- A process that connects and sends nothing is shut down when it is the oldest of the 16 unclassified connections, and after 2 seconds in any case; it can still make every other new connection past the limit wait up to 0.25 s for room. The service has no per-process limit.
- An owner request takes a reserve place for as long as it runs. The classification is by operation name before the token is checked, so a request with a made-up name or no token also takes a place briefly.
- Health scans every pending delivery older than the moment of the call to find the overdue ones, because the
  threshold can differ per principal. The scan is bounded by the pending quota of each principal.
- The memory of the last cleanup is lost when the service restarts.
- A start takes a late report of an earlier session, sent from the same process, for a replacement and ends.
- A `not_posted` that arrives more than 8 days late can make mail seen by an older, deleted start count again.
- After a restart the service believes the wall clock: a clock set wrong while it was stopped moves the windows
  of starts, and starts that lie in the future then still count.
- `stop()` is bounded by the grace periods only while no request is stuck in the store; a request
  blocked on an external writer can delay the close by up to the busy timeout.
- Any process of the same user that connects first after a fresh install can claim the owner
  credential with `owner.credential`; the installer should call it right after the first start.
- The service reads `store.busy_timeout`, `service.frame_max`, `cleanup.interval`, `limits.connections` and
  `service.request_deadline` once, at start.
