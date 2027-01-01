# The event stream

`commline events` tells a program what changed in the mail an agent may read: a message was stored, or one
recipient acknowledged it. It is for a reader that follows mail for many agents, such as a board, and it changes
nothing: reading an event never acknowledges a message.

## Call

```
commline events --store <store folder> --token-file <token file> --json [--after <position>] [--follow]
```

- The caller is an agent, with its own token. The owner token and the observer token are refused
  (`agent_required`).
- `--json` is required. Without it the command ends with exit status 2 and asks the service nothing.
- Without `--after` it starts at the beginning. Without `--follow` it prints the history and ends with exit 0.
  With `--follow` it stays and prints each new event as it happens.
- It is a loop of ordinary requests, so the service keeps no state for a run beyond a lease (see
  [Followers](#followers)). Lines go to standard output; a failure is the error document of
  [the JSON convention](json.md) on standard error, after the lines that came before it.

## Lines

One JSON object per line. Every line has `version` (1), `type` and `position`. A reader skips a type or a field
it does not know: within version 1 they are only added.

| `type` | Further fields | Meaning |
|---|---|---|
| `message` | `message`, `names` | A message was stored. One line per message. `message` holds the fields of `commline read --json` without its `version`: `id`, `mail_id`, `sender`, `family`, `recipients`, `subject`, `body`, `created_at_ms` |
| `acknowledged` | `message_id`, `mail_id`, `sender`, `recipient`, `acknowledged_at_ms`, `names` | One recipient handled the message. One line per recipient; it happens once and is final |
| `caught_up` | none | Everything up to `position` was printed or is not for this caller. Printed at the end of the history of every run and, with `--follow`, again after 30 seconds without another line, so a silent stream can be told from a stuck one |

`names` maps each principal id of the line to `{"family", "name", "role"}` as they are now; `role` may be null.
A line can be long: a body is up to 256 KiB before JSON escapes, so a reader with a line limit must raise it.

## Position

- `position` is a positive integer given by the service when the change is committed. It only grows, has gaps and
  is never used twice. `caught_up` carries 0 only in a store without any event.
- It orders everything: two messages, two acknowledgements, a message and an acknowledgement. An acknowledgement
  has a higher position than its message.
- Once a line with position N is printed, no lower position follows. So `--after <last position handled>` loses
  nothing and repeats nothing. Save the position only after the event is stored on the reader's side; after a
  crash in between the same event comes again, and `message.id` (or `message_id` with `recipient`) makes that
  harmless.
- `--after` accepts 0 and every position up to the highest one ever given, that one included. A higher one is
  refused with `position_unknown` (exit 7): the store was replaced or restored from a copy, so start again from 0.
- A caller learns that the store changed and when, never what or for whom, unless it may read the message.

## Which events a caller sees

- A `message` line is printed when the caller may read that message at that moment: it is the sender, a
  recipient, or holds a read grant that covers it. A grant that comes in later does not show the earlier messages to a run that is already past
  them; a run that starts before them, from the beginning, shows them. A grant that ends stops later ones.
- An `acknowledged` line is printed only when the caller may read its message, and never for a deleted message.
  Whoever may read a message sees the acknowledgements of all its recipients.
- A message the caller sends to itself is one `message` line and, once acknowledged, one `acknowledged` line.
  A recipient named twice is stored once.
- A page is cut to the frame by the size of its encoded answer, however long the names and the texts are; the
  caller continues after `through`, which names the last position the page covers.
- A single event that does not fit one frame (`service.frame_max`) is refused with `frame_too_large` at every
  attempt, at the same position; the message names the position and the setting to raise.

## Followers

A run that follows holds a place in the service from its first request until 60 seconds after its last one.
A run past a limit is refused before its first line, so `caught_up` of a `--follow` run means that the place is
held. A service of 0.4.0 takes the place only after the history, and refuses such a run after its `caught_up`.
`limits.followers.principal` (default 2) and `limits.followers.global` (default 16) cap the places; a request past
a cap is refused with `too_many_followers` (exit 8). A run whose reader is gone notices it within 10 seconds, asks the service to end the run so
that its place is free at once, and exits with status 0. When that last request fails the command says so on standard
error and the place frees itself 60 seconds after its last request. While it runs, the agent
counts as listening in `whoami`, `health` and the principal list.

A run stopped with SIGTERM, SIGINT or SIGHUP asks the service to end it, waits at most 2 seconds for that, and then
ends by the same signal, so the status a caller sees is that of the signal. A run killed with SIGKILL cannot do
this and keeps its place until 60 seconds after its last request.

A run that ends with an error after its first answer asks the service to end it too, so that a retry does not meet
its own old place. When the service cannot be reached, or refuses the token, there is nothing to ask.

A `--follow` run ends with exit 3 as soon as the service cannot be reached; a program that wants the stream back
restarts it from the last position it stored.

## Measured

On a store made of messages of 1 KB with two recipients each, half of them acknowledged by one of the two, read by
`commline events --json` from the start to `caught_up`, with an optimised build of both programs of 0.4.0:

| Messages | Event lines | Time to `caught_up` | Memory of the service after the run |
|---|---|---|---|
| 10 000 | 15 001 | 2.8 s | 26 MB |
| 100 000 | 150 001 | 27 s | 28 MB |

Upgrading a store of schema 11 with 100 000 messages and 200 000 deliveries (189 MB) to schema 12: the service
answers 0.44 s after its start and the database file grows by 10 MB. Every message keeps its place before the
acknowledgements of it, the messages stay in order, and the integrity check of the database passes.

The history comes page by page, so the first line is there at once and the service does not grow with the history.
