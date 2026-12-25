# The agent documents, version 1

`send`, `inbox`, `read`, `wait` and `whoami` (wire operations of the same names, commands `commline send`,
`inbox`, `read`, `wait` and `whoami` with `--json`) each return one document that an agent, or a program that
drives agents, can read. This page is the only list of their fields. A test compares the documents
the service produces with the tables below, so a field that is removed, renamed or retyped in the
code, or in this page alone, fails the build. `commline ... --json` prints the document the service
sent, unchanged.

## Stability rule

Each document has a version, the integer field `version`. This page describes version 1.

- Within version 1 fields are only added. A reader ignores a field it does not know.
- Renaming or removing a field, or changing its type or its meaning, needs version 2.
- The wire operations and the command line keep their other contracts (see [service](service.md)
  and [cli](cli.md)).

`commline wait --until-mail --json` prints the `wait` document below, with `outcome` `mail`; it has no
time limit, so it never prints `timeout`. It gives up after 10 answers in a row that are neither mail nor a
timeout, with one `invalid_response` document and exit 8; a timeout, or a restart of the service in between, starts
the count again. Its other failures are error documents, for example exit 11 with `not_installed` when the store
folder is gone. Not covered by this page: `acknowledge` and the documents
of the owner commands. A failure under `--json` is the error document of [the JSON convention](json.md). The health document has [its own page](health.md).

## The Mail-Id

A Mail-Id is a name that the sender gives a message and keeps for it, so that it can say later
which message it meant. A Mail-Id that a sender gives is a UUID in the form `8-4-4-4-12` hex digits, of any version, in either
case; it is stored and returned in lower case.

- A message sent without one gets its own message id as its Mail-Id, so every message has one.
- It is unique per sender: two senders may use the same one, one sender may not use it twice. A
  second send with the same Mail-Id fails with `duplicate_mail_id` and stores nothing.
  The mail programs therefore match a Mail-Id together with its sender
  (see [their interface](agent-mail/interface.md)).
- A Mail-Id that is not a UUID fails with `invalid_mail_id` and stores nothing.
- It never changes. It is seen by exactly those who may read the message.
- It is held while the message is stored. A repeated send with the same Mail-Id is refused as a
  duplicate while any delivery of the first message is pending, and for `retention.messages.live`
  days after its last acknowledgement. The next cleanup run after that deletes the message and
  frees the Mail-Id, so the sender may use it again.
- Treat it as an opaque string. It is a UUID when the sender gave one, and the message id when the
  sender did not, and a message id is not promised to be a UUID.

## Fields

A path with `[]` names a field of every element of an array. A type with `or null` can be `null`.

### send

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | The version of this document: `1` |
| `id` | string | The id of the stored message |
| `mail_id` | string | Its Mail-Id: the one given, in lower case, or the message id (opaque) |

### inbox

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | The version of this document: `1` |
| `entries` | array | The pending messages of the caller, oldest first, at most one page |
| `entries[].id` | string | The id of the message |
| `entries[].mail_id` | string | Its Mail-Id |
| `entries[].sender` | string | The id of the sender |
| `entries[].subject` | string | The subject |
| `entries[].created_at_ms` | integer | When it was sent, in milliseconds since 1970-01-01 UTC |
| `next` | integer or null | The cursor for the next page (`--after`); `null` after the last page |

### read

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | The version of this document: `1` |
| `id` | string | The id of the message |
| `mail_id` | string | Its Mail-Id |
| `sender` | string | The id of the sender |
| `family` | string | The family of the sender |
| `recipients` | array | The recipients the sender named, in the order given |
| `recipients[]` | string | The id of a recipient |
| `subject` | string | The subject |
| `body` | string | The body |
| `created_at_ms` | integer | When it was sent, in milliseconds since 1970-01-01 UTC |

### wait

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | The version of this document: `1` |
| `outcome` | string | `mail` when mail is pending, `timeout` when the time given ran out first |

### whoami

`commline whoami --json`, wire operation `whoami`, for any token the service knows: a principal's, the owner's
the observer's or the starter's. One shape for every kind of caller; a part that does not apply to the kind is `null`.

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | The version of this document: `1` |
| `kind` | string | `principal`, `owner`, `observer` or `starter` |
| `principal_id` | string or null | The id of the principal; `null` for the owner, the observer and the starter |
| `family` | string or null | Its family |
| `role` | string or null | Its role, a free label; `null` without one |
| `name` | string or null | Its display name |
| `listening_since_ms` | integer or null | The start of its oldest parked `wait`, in milliseconds since 1970-01-01 UTC; `null` when it is not listening |
| `pending` | integer or null | How many messages wait in its inbox: the same count `inbox` lists and `principal list` shows |
| `rights` | object | What the caller may do |
| `rights.operations` | array | The wire operations the kind may call, sorted |
| `rights.operations[]` | string | The name of an operation |
| `rights.send_to_families` | array or null | The families the principal may send to, its own included, sorted; `null` for the owner, the observer and the starter |
| `rights.send_to_families[]` | string | A family name |
| `rights.read_grants` | array or null | The read grants that apply to the principal now: not revoked, not expired, held by the principal or by its family; `null` for the owner, the observer and the starter |
| `rights.read_grants[].target_kind` | string | `principal`, `family` or `global`: what the grant opens |
| `rights.read_grants[].target` | string or null | The id of the principal or the name of the family; `null` for `global` |
| `rights.read_grants[].expires_at_ms` | integer or null | When the grant ends; `null` when it does not |

`rights.read_grants` lists every grant the owner made, those that schema 10 made for former heads included. The document never names another principal's token, inbox or settings, and never says who holds a grant. The
operations of each kind:

| Kind | Operations |
|---|---|
| kind `principal` | `acknowledge`, `events`, `inbox`, `presence.report`, `read`, `send`, `setting.get`, `setting.list`, `wait`, `whoami` |
| kind `owner` | `activity.list`, `credential.issue`, `grant.add`, `grant.list`, `grant.revoke`, `health`, `health.cleanup`, `observer.issue`, `observer.revoke`, `owner.credential`, `principal.create`, `principal.disable`, `principal.enable`, `principal.list`, `rule.add`, `rule.list`, `rule.remove`, `setting.audit`, `setting.get`, `setting.list`, `setting.set`, `start.list`, `start_rule.add`, `start_rule.list`, `start_rule.remove`, `starter.issue`, `starter.revoke`, `whoami` |
| kind `observer` | `health`, `principal.list`, `start.list`, `whoami` |
| kind `starter` | `start.list`, `start.report`, `start.reserve`, `start.waiting`, `whoami` |

A token the service does not know, or one that was revoked, or one of a disabled principal, is refused as for every operation (`token_required`, `unknown_token`, `token_revoked`, `principal_disabled`), and no document is printed.

## Example

```json
{"version": 1, "id": "3d0c9a52-6e4f-4b1a-9c27-5a8e1f6b7d04", "mail_id": "9f2c4b7e-1a3d-4e5f-8a6b-0c1d2e3f4a5b"}
```
