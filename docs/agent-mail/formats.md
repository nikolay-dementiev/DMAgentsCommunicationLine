# Formats

## File mailbox entry

```
## YYYY-MM-DD HH:MM [FROM -> TO: TAG] subject
Mail-Id: <uuid> route=<mode> sender=<principal id>

<body>
```

Every line that starts with `## ` is an entry. The header is the line the existing file-mailbox
scripts match with `^## .*-> ROLE:`. `Mail-Id:` is the line right after it. An entry
without one is shown with the key `file:<line>:<hash8>`. The Mail-Id is a UUID; a `Mail-Id:` line
anywhere else is part of the body.

`sender=` is optional: a sender that has a commline identity writes its principal id (a UUID) there;
any other value is ignored. It is a
claim of whoever wrote the entry, used only to join the file copy and the commline copy of one message
when the header's role names none of the reader's peers. commline authenticates the sender of its copy
and keeps (sender, Mail-Id) unique, so the claim can join only the message of that sender with that
Mail-Id. Copies that are joined and disagree are a conflict, and `read` shows both. An entry without the
field, as earlier releases wrote it, stays an item of its own. Where the header's role names none of
the reader's peers, `from`, `tag` and `subject` of a joined item are those of the commline copy.

An entry is delivered only when it is whole: a write that fails takes its own bytes back, and a cut
entry does not stop a `resend` from writing the message.

A reader shows a last entry whose line has no end and warns on standard error that it may be cut. The
status does not change: the entry is shown, nothing is missing from the read, and another writer may
still be writing it. A write that stopped exactly at a line end cannot be told from a short entry.

## Cursor

`<ROLE>.seen` holds one decimal line number and a newline: the line of the newest header addressed
to the role that was marked as read. Acknowledging an item moves it forward to that item's line and
never backward. When an earlier entry is still unhandled the cursor stops before it and `ack` of a
later entry reports the file copy as failed until the earlier one is handled. A cursor that is not
a number, cannot be read or is beyond the end of the mailbox is reported on standard error and read
as 0, so every entry is shown.

Lines are counted by the LF byte, as `grep -n` counts them; a trailing CR is not part of a line.
A body or subject that would put a `## ` line or a line end into an entry is refused.

## Ledger

`ledger.jsonl` in the state folder: one JSON object per line, append-only. Fields: `v` (1), `key`
(`mid:<mail-id>` or `pos:file:<line>:<hash8>`), `at_ms`, and `from` (the sender) with a `mid:` key.
A record without `from`, as earlier releases wrote it, counts for every sender of that Mail-Id. A line that cannot be read is counted and
shown by `status`; a torn last line gets a newline before the next record; mail is then shown rather than hidden.

## Outbox

`outbox/<mail-id>.json` (mode 0600): `v`, `mail_id`, `to`, `tag`, `subject`, `body`, `route`,
`results` (channel to `pending`, `delivered` or `failed`), `created_ms`. It is written before any
channel is touched; `resend` finishes what it records.

## Event log

`events.jsonl`: one object per line with `v`, `at_ms`, `op`, `kind`, `channel`, `detail`,
`mail_id`. It never holds a body or a token. A `status` run adds one `status_run` event whose
`detail` is `mode=<mode> source=<script|cache|none>`; the switch kit reads it as proof that the facade
ran against the view script.

## Channel state

`channel-state.json`: `v` and `channels`, each channel with `degraded_since_ms`, `wake_reported`,
`last_probe_ms`, `reason`. A file that cannot be read is reported on standard error and replaced
by the next write.

## Locks

`waiter.lock` (held with `flock` while a waiter runs), `ledger.lock`, and the mailbox lock named by
`file.lock`.
