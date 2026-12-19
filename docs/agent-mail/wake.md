# mail-wake

`mail-wake` tells the person when mail waits for an agent and nothing is going to deliver it: no `wait` is parked,
no hooked turn is about to end, nobody has the mail open. It shows a macOS notification and nothing more. It never
reads the text of a message, never acknowledges anything and never starts a session.

It is a seventh mail program, placed by `commline install` beside the others. Install does not start it.

## What it needs first

`mail-wake` watches what the mail programs know, so three things must exist before `enable` is useful:

1. The settings file `~/.config/agent-mail/agents_settings.json`. No program makes it: you write it, and every mail
   program needs it to exist. [The master file](kit.md#the-master-file) describes it. Without it nothing is watched.
2. A family in it, with its agents.
3. For a family whose agents use `commline`, its `observer_token_file`: the observer token that
   `commline observer issue` writes, given to the family in the settings file.

`mail-wake status` says which of these is missing, with the path: "does not exist" and "cannot be read" are two
different lines, and a family without an observer token is named. `enable` ends with the line
`check with: mail-wake status`. When a file it keeps cannot be read, `status` says "unknown" on its first line and
`status --json` gives `null` for `running`; it does not say that the program is stopped.

## Start and stop

```
commline mail-wake enable
commline mail-wake disable
```

`enable` writes `<home>/Library/LaunchAgents/com.commline.mail-wake.plist` (mode 0644, no environment, no token),
loads it, and starts the program now and at every login. `disable` unloads it and removes the plist, when both are
this program's. `enable` writes the new plist before it stops a job that is already loaded, so a failed write leaves
that job running. `commline uninstall` runs `disable` first when the plist exists, and stops when that fails, so a
program is never removed from under its login item. It asks launchd only when the plist exists: a job that is
still loaded after its plist was deleted by hand is stopped with `launchctl bootout gui/<uid>/com.commline.mail-wake`.
`--home <folder>` works as for `install`.

macOS lists the agent under Login Items and the person may switch it off there. The heartbeat then goes stale and
`mail-status` stops saying `notify`.

An upgrade replaces the program file. The running copy sees its own file change, checks the new file the way
`enable` does, and exits; launchd starts the new one within a minute. A file that does not pass the check is
ignored and logged.

## Commands

```
mail-wake run
mail-wake status [--json]
mail-wake pause (--all | --family F | --agent NAME [--family F]) (--for 30m|2h|1d | --forever)
mail-wake resume (--all | --family F | --agent NAME [--family F])
mail-wake detail names|minimal
mail-wake notify-test
```

- `run` is what launchd runs. One copy only: a second one exits at once.
- `status` says whether it runs, when it last looked at mail, how many agents it watches (by source and by
  family), every reason something is not watched, which sources are failing, what is paused and the `detail`
  setting, the last notification the system would not show (category and time, kept until one is shown) and every
  file it cannot read (lock, heartbeat, state), each as a `problem:` line. With `--json` the same as one
  document. A program that runs and watches no agent says so in its first line: it is not "running".
- `pause --all --forever` is the everyday switch. A pause is written to `wake.json` by principal id (or
  `family/name` for an agent without a commline channel), never by a bare name. `--for` takes minutes, hours or
  days and at most 365 days. Ended pauses are dropped.
- `detail names` (the default) puts the name of the agent and the count in the notification. `minimal` says only
  that mail waits and how many agents have it, and builds no text from your folders or names.
- `notify-test` shows one fixed notification. It reads no mail.

Exit status: 0 done, 1 failed, 2 usage error (nothing was changed), 3 refused (for example a `notifications` field
of `wake.json` that cannot be read is left as it is).

## When the person is told

An agent is **unreachable** when mail waits and none of these holds: a `wait` is parked (the service says
`wakes`, or the waiter lock of a file agent is held); a hooked session is mid-turn and its client shows mail at
the end of the turn (`turn_end`, taken as ended after 4 hours); the agent is paused or disabled.

- The notice comes when the mail has been unreachable for the grace of 2 minutes. A turn or a wake restarts the
  grace; what was already told stays told, so an agent that keeps one message open over short turns is announced
  once, then reminded.
- A parked waiter that ended woke its agent, whether or not the mail it woke for is already read when
  `mail-wake` next looks. The next notice waits at least 30 minutes from that wake.
  If the session reported that it ended, only the 2 minutes count. The cost: a closed session without hooks is
  told up to 30 minutes late.
- Up to 3 reminders, 30 minutes apart, then silence for that batch. Mail that rises above the count already
  told is news after its own grace. When the count falls the remembered count falls with it.
- The batch ends when nothing is pending.
- Several agents ready in one tick become one notification. A dual agent counts the larger of its two counts.
- At most 10 notifications an hour. Nobody is marked told when the limit holds mail back: it goes with the next
  tick that has room, and the text says how many were held back.
- A source that fails for a tick leaves its agents as they were; a count that could not be read is not zero. A dual
  agent (a file mailbox and `commline`) is frozen as a whole while either of its sources fails: nobody is told
  about it, or stops being told, on half of an old picture. The failure notice after an hour covers the rest.
- After a sleep (a gap of 5 minutes or more between two looks) the grace starts again.
- Before a notice is shown the list is read again when it is older than the tick, so an agent that has just
  handled its mail is not announced.
- A retired family lives on `commline` alone and is watched like any other.

A source that fails for one hour without a break gives one notification with fixed text; the next comes only after
the source worked again and failed anew. `pause --all` silences it. It counts toward the hourly limit. A week of
`pause --all` is told once, then every week.

## What the notification says

With `detail names` the title names the agent and the count, and the body says what to do: when the client and
the folder of the agent are known, it names them ("Open <client> in <folder> and ask: check mail"). `minimal`
names neither.

Names go through one filter: control characters and line breaks are dropped and the text is cut (80 characters
for the title, 200 for the body). The text of a message, its sender and its subject are never read into a
notification, a log, the state file, `status` or a child's command line. The title starts with a fixed word, so no
argument begins with a dash. The notification is shown by `/usr/bin/osascript` with a constant script; the text
reaches it as two arguments.

## What it watches

- The `commline` channel: one `principal list` per store, with the observer token of the family. Disabled
  principals and families outside the master are skipped.
- The mailbox, ledger and read position of file and dual agents, looked at by size and time and read again only
  when one of them changed. A mailbox that is not a plain file of yours, or larger than 8 MiB, is a problem of that
  agent and not read.

The token file is read at every tick and never kept.

## Files

| File | Where | Holds |
|---|---|---|
| `wake.json` | `<home>/.config/agent-mail/` | the bindings of `mail-hook` and the `notifications` field (pauses, `detail`) |
| `mail-wake-state.json` | `<home>/Library/Application Support/agent-mail/wake/` | counts and times, per agent |
| `mail-wake-heartbeat.json` | same | the time of the last tick |
| `mail-wake.log` | same | one line per problem, a category and a name of your own set-up |
| `mail-wake.lock` | same | the one lock of `run` |

All are mode 0600 in a folder of yours. `wake.json` keeps keys it does not know.

## Limits

| What | Limit |
|---|---|
| list of principals read | every 60 s |
| mailboxes looked at | every 15 s |
| grace before a notice | 120 s |
| wait after a waiter ended | 30 minutes |
| reminders | 3, every 30 minutes |
| notifications | 10 an hour |
| a hooked turn taken as ended | 4 hours |
| a gap taken as a sleep | 5 minutes |
| failure notice after | 1 hour |
| notice of a week of pause | 7 days |
| heartbeat stale after | 3 list intervals |
| the notifier | 5 s |
| one child program | 10 s |
| output of one child | 16 MiB (the shared limit of the mail programs) |
| agents per source | 2000 |
| mailboxes read in one tick | 64 |
| entries of a pause | 1000 |
| state file | 1 MiB |
| log | 1 MiB |

There are no settings for them.

## Limits of what it can promise

- A notification that macOS refuses is not retried in a loop: the batch counts as
  told and the first reminder follows after 30 minutes. `status` and `mail-wake.log` say so, and the log names
  the cause as `notifier_failed`.
- macOS attributes a notification shown by `osascript` to Script Editor. The permission, the style and the Focus
  rules that apply are those of Script Editor, so allow it in System Settings, Notifications. A click opens
  Script Editor, so the text carries the instruction and never depends on a click.
- Any process of your user can post a look-alike notification. A notification is not authenticated.
- With `detail names` a locked screen may show agent names. Choose `minimal` if that matters.
- `mail-status` says `notify` for an agent only when `mail-wake` is alive (a fresh heartbeat), sees the agent,
  has not paused it, and nothing else delivers its mail.
- Downgrading to a release without `mail-wake` is refused by the check of the mail manifest.

## Manual checks

These need your Mac and are not done by any test:

1. `commline mail-wake enable`, then `mail-wake notify-test`: a notification appears. The first run may ask for
   the permission of Script Editor.
2. Put mail in front of an agent with no session open: one notification after about two minutes, a reminder after
   half an hour.
3. Start `wait` for that agent: no notification.
4. `mail-wake pause --all --forever`: nothing is shown; `mail-wake resume --all`.
5. `commline mail-wake disable`; the plist is gone and the program does not run.

## For the 0.3 notes

`mail-wake` is new, off until `commline mail-wake enable`, and removed cleanly by `commline uninstall`. The
service no longer reports `notify` as a value of `reach`, and `wait --watch` is gone: both promised more than a
program of the service can know.
