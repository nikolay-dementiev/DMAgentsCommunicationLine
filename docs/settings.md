# Settings catalog

The catalog is the single place where a shipped tunable number is written:
`Sources/CommunicationLineStore/Resources/settings-defaults.json`. Product code reads defaults from the
catalog and never repeats them. The catalog is settled as of the v0.2 release.

## Resource format

`{"settings": [ ... ]}`, one entry per key:

| Field | Meaning |
|---|---|
| `key` | dotted name, unique; by convention lower case with underscores inside a part |
| `type` | `integer`, `duration`, `bytes`, `boolean` or `enum` |
| `unit` | optional unit text of a numeric value (`seconds`, `days`, `bytes`, ...) |
| `default` | integer, boolean or string, valid for the entry's own type and range |
| `range` | optional `{"min": n, "max": n}`; either bound may be omitted |
| `values` | the allowed strings of an `enum` |
| `scopes` | the scopes that may hold a value: `global`, `family`, `principal` |
| `description` | what the setting controls |

Loading refuses text that is not a valid catalog resource (`SettingsCatalogError.malformed`), an unknown type
or scope, a duplicate key, and a default that is not valid for its own definition.

## Effective value

The value that applies to a caller is the first of: the stored principal value, the stored family value, the
stored global value, the default. A stored value in a scope that the key does not allow is ignored.

## The settings list document

`commline setting list --json` prints this document, and the operation `setting.list` answers it. It is version
1 of the convention of [json.md](json.md). One entry per catalog key, sorted by key. The value and its source
come from the same function as `setting get`, so the two never disagree. The owner and the principals may ask;
the observer is refused with `owner_required`.

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | 1 |
| `settings` | array | one entry per catalog key, sorted by key |
| `settings[].key` | string | the key |
| `settings[].type` | string | `integer`, `duration`, `bytes`, `boolean` or `enum` |
| `settings[].unit` | string or null | the unit of a number, null when the key has none |
| `settings[].default` | integer, boolean or string | the catalog default |
| `settings[].minimum` | integer or null | the lower bound, null when open |
| `settings[].maximum` | integer or null | the upper bound, null when open |
| `settings[].allowed_values` | array or null | the allowed strings of an `enum`, else null |
| `settings[].scopes` | array | the scopes the key allows, sorted |
| `settings[].description` | string | what the setting controls |
| `settings[].value` | integer, boolean or string | the value that applies to the caller |
| `settings[].source` | string | `principal`, `family`, `global` or `default`: the scope the value came from |
| `settings[].stored` | array or null | the owner only: every stored value of the key, sorted by scope and subject; null for a principal |
| `settings[].stored[].scope` | string | `global`, `family` or `principal` |
| `settings[].stored[].subject` | string or null | the family or the principal id; null for `global` |
| `settings[].stored[].value` | integer, boolean or string | the stored value |

A principal's answer is built from its own principal row, its own family row and the global row only; a value
stored for another family or another principal never appears in it. The owner's `value` is the global value or
the default, as for `setting get`.

## The settings audit document

`commline setting audit --json` prints this document, and the operation `setting.audit` answers it. It is
version 1 of the convention of [json.md](json.md). Only the owner may ask; any other token is refused with
`owner_required`. The records are the append-only trail of every change made with `setting set`, oldest first,
paged like `activity`: `after` is the id of the last record seen, and a page holds at most `messaging.page_size`
records. It differs from `activity` in one thing: `next` is always present, a cursor or null on the last page,
so a reader has one shape.

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | 1 |
| `records` | array | the records of this page, oldest first |
| `records[].id` | integer | the id of the record; it orders the trail and is the cursor |
| `records[].at_ms` | integer | when the change was made, in milliseconds since 1970 |
| `records[].actor` | string | who made it: `owner` |
| `records[].key` | string | the setting that changed |
| `records[].scope` | string | `global`, `family` or `principal` |
| `records[].subject` | string or null | the family or the principal id; null for `global` |
| `records[].old_value` | integer, boolean, string or null | the value stored at exactly this address before the change; null when the address held none and the default applied |
| `records[].new_value` | integer, boolean or string | the value stored by the change |
| `next` | integer or null | pass it as `after` for the next page; null after the last page |

## Changes

A change names an address (key, scope and, for family and principal, the subject), a value and an actor. The
service checks that the key exists, the scope is allowed, the subject matches the scope, the actor is not
blank and the value fits the type and range. It then writes the value and an audit row in one transaction.
Deciding who may change a setting is not part of this layer.

## Keys of this version

| Key | Type | Default | Range | Scopes |
|---|---|---|---|---|
| `store.busy_timeout` | duration, milliseconds | 5000 | 0..60000 | global |
| `retention.messages.live` | duration, days | 90 | 1..3650 | global |
| `retention.activity.live` | duration, days | 90 | 1..3650 | global |
| `cleanup.interval` | duration, seconds | 300 | 1..300 | global |
| `storage.budget` | bytes | 5000000000 | at least 1 | global |
| `storage.warning_percent` | integer, percent | 80 | 1..98 | global |
| `health.threshold` | duration, seconds | 1800 | 60..86400 | global, family, principal |
| `messaging.wait` | duration, seconds | 900 | 0..900 | global |
| `messaging.subject_max` | bytes | 512 | 1..512 | global |
| `messaging.body_max` | bytes | 262144 | 1..262144 | global |
| `messaging.page_size` | integer, messages | 100 | 1..100 | global |
| `wire.recipients` | integer, recipients | 32 | 1..256 | global |
| `quota.messages.assigned_per_principal` | integer, deliveries | 100000 | 1..1000000 | global |
| `limits.waits.global` | integer, waits | 128 | 0..4096 | global |
| `limits.waits.principal` | integer, waits | 2 | 0..64 | global |
| `limits.followers.global` | integer, runs | 16 | 0..256 | global |
| `limits.followers.principal` | integer, runs | 2 | 0..16 | global |
| `limits.starts.warm.principal` | integer, starts | 6 | 0..1000 | global |
| `limits.starts.warm.global` | integer, starts | 20 | 0..10000 | global |
| `limits.starts.cold.principal` | integer, starts | 1 | 0..1000 | global |
| `limits.starts.cold.global` | integer, starts | 3 | 0..10000 | global |
| `limits.starts.pair` | integer, starts | 12 | 0..10000 | global |
| `limits.starts.root` | integer, starts | 6 | 0..1000 | global |
| `limits.starts.depth` | integer, letters | 3 | 0..100 | global |
| `limits.starts.budget.short` | integer, cents | 1500 | 0..10000000 | global |
| `limits.starts.budget.week` | integer, cents | 8000 | 0..100000000 | global |
| `starts.price.warm` | integer, cents | 50 | 0..100000 | global |
| `starts.price.cold` | integer, cents | 300 | 0..100000 | global |
| `starts.warm_window` | integer, seconds | 3300 | 0..86400 | global |
| `limits.connections` | integer, connections | 256 | 1..4096 | global |
| `service.request_deadline` | duration, seconds | 10 | 1..300 | global |
| `limits.connections.owner_reserve` | integer, connections | 8 | 0..1024 | global |
| `retention.activity.max_rows` | integer, records | 1000000 | 1000..100000000 | global |
| `limits.activity.refusal_window` | duration, seconds | 60 | 0..3600 | global |
| `storage.refusal_percent` | integer, percent | 95 | 1..100 | global |
| `messaging.wait_recheck` | duration, seconds | 5 | 1..60 | global |
| `service.frame_max` | bytes | 2097152 | 4096..16777216 | global |

The `limits.starts.*` and `starts.*` keys bound how often the service admits the start of an agent. A window is
5 hours for the warm and cold counts and the short budget, 24 hours for a pair and 7 days for the week budget. Zero as
a count or budget limit admits nothing; a depth of zero admits only letters written outside a start. The prices are weights for admission, not the bill of the client. A start that was not posted
costs 0 cents and still counts as a start.

`messaging.wait` is the default and the maximum time a wait may stay parked; zero turns parked waits off, so a wait only reports pending mail.
The subject and body limits count UTF-8 bytes. The three `messaging.*` size keys are v0.1 proposals that split the
`wire.text` limits of the design into one key each; they are settled as of the v0.2 release.
`service.frame_max` is a v0.1 proposal too: the largest frame on the service socket. The default admits a message at
the size limits even when every character is escaped in JSON. The service reads it once, at start.

Where the design has a row, the v0.1 key uses its name and default:

| Key | Design row |
|---|---|
| `retention.messages.live`, `retention.activity.live`, `cleanup.interval` | SPEC-SETTINGS rows of the same names (`cleanup.interval` is a periodic interval, range 1..300 seconds) |
| `storage.budget`, `storage.warning_percent`, `health.threshold` | SPEC-SETTINGS rows of the same names |
| `wire.recipients` | SPEC-SETTINGS `wire.recipients`, default 32. The range 1..256 is a v0.1 proposal |
| `quota.messages.assigned_per_principal` | The `assigned_per_principal` member (100000) of the composite `quota.messages` row. A v0.1 proposal that makes it a key of its own |
| `limits.waits.global`, `limits.waits.principal` | The `global` (128) and `principal` (2) members of the composite `limits.waits` row. A v0.1 proposal that makes each a key of its own. Zero admits no parked wait |

`limits.connections` and `service.request_deadline` have no design row and are v0.1 proposals. A connection past
`limits.connections` is answered `too_many_connections` and closed. `service.request_deadline` is the time a client has to send its
whole request, counted from the accept, and to take the answer; the per-read timeout alone cannot stop a client that sends one byte at a time.
`cleanup.interval`, `limits.connections` and `service.request_deadline` are read once, at start. A zero in the design
means "disabled"; the v0.1 ranges for these three start at 1.

The keys added in 0.2 (W2) came with 0.2:

- `limits.connections.owner_reserve`: how many of `limits.connections` places only an owner request may use (see [service](service.md#connections-and-descriptors)). Read once, at start. Zero keeps nothing back; the service always leaves at least one place to agents.
- `retention.activity.max_rows`: cleanup deletes the oldest activity records beyond this number, whatever their age.
- `limits.activity.refusal_window`: a refusal with the same outcome is recorded once per window, the next record names how many were left out. Zero records every refusal.
- `storage.refusal_percent`: from this share of `storage.budget`, `send` is refused with `storage_full`. Keep it above `storage.warning_percent` so the warning comes first; the service does not enforce the order.
- `messaging.wait_recheck`: how often a parked wait checks that its principal may still read.

The retention keys count whole days from the time of the newest acknowledgement of a message (mail: a message with several recipients is judged when all of them have acknowledged) or of the request (activity).
