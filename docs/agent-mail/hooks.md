# `mail-hook`: an agent is told of mail when its turn ends

`mail-hook` is a program that a client runs when a turn of the agent ends. If mail for that agent waits and
the agent has not been told of it yet, the client takes one more turn with a fixed text that names the command
to read the mail. The text never holds anything that came with the mail.

It does nothing until you add an entry to the client's configuration and bind a folder to an agent. No program
of this project writes a client's configuration.

| Client | State |
|---|---|
| Claude Code | not checked by hand yet |
| Codex | not checked by hand yet |

The program is installed with the other mail programs in `Library/Application Support/agent-mail/bin/`. In the
commands below, replace `<home>` by your home folder: the paths must be absolute.

## 1. Bind a folder to an agent

A session is the agent of the folder it runs in, and only of that folder: not of a folder below or above it. A bound folder that is replaced by a link stops counting. A client
reports the folder the session is in now: an agent that ran `cd` into a subfolder and ends its turn there is not
that agent, and `hook-events.jsonl` says so. The command in the wake text is quoted for a POSIX shell.

For an agent of the mail programs (`agent-mail --as <name>`):

```bash
'<home>/Library/Application Support/agent-mail/bin/mail-hook' bind --config '<home>/.config/agent-mail/wake.json' --client claude-code --folder '<home>/project' --as builder
```

`--settings-dir` and `--state-dir` name other folders than the usual ones, as for `agent-mail`.

For an agent that has only `commline`:

```bash
'<home>/Library/Application Support/agent-mail/bin/mail-hook' bind --config '<home>/.config/agent-mail/wake.json' --client codex --folder '<home>/other' --name reviewer --store '<home>/Library/Application Support/commline/store' --token-file '<home>/reviewer.token' --commline '<home>/Library/Application Support/commline/bin/commline'
```

`bind` asks the agent's mail first and writes nothing when it does not answer, or when the token file belongs to
another name. It refuses `/`, your home folder and a second entry for one client and folder.

## 2. Add the entry to the client

### Claude Code

In `.claude/settings.json` of the project, or in `~/.claude/settings.json`:

```json
{
  "hooks": {
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "<home>/Library/Application Support/agent-mail/bin/mail-hook",
            "args": ["stop", "--client", "claude-code", "--config", "<home>/.config/agent-mail/wake.json"],
            "timeout": 10
          }
        ]
      }
    ]
  }
}
```

With `args` no shell is involved, so spaces need no quoting. Interactive sessions run hooks only after the
folder is trusted; `claude -p` and SDK sessions do not ask.

Other programs, among them Cursor and Devin, may run the hooks of `~/.claude/settings.json` too. `mail-hook`
ignores input that names them, but that is not a proof: put the entry in the project's settings if you use
such a program.

### Codex

In `~/.codex/hooks.json` (or `$CODEX_HOME/hooks.json`):

```json
{
  "hooks": {
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "'<home>/Library/Application Support/agent-mail/bin/mail-hook' stop --client codex --config '<home>/.config/agent-mail/wake.json'",
            "timeout": 10
          }
        ]
      }
    ]
  }
}
```

Codex skips a hook until you trust it with `/hooks`, and again after it changes.

## 3. Check

```bash
'<home>/Library/Application Support/agent-mail/bin/mail-hook' check --config '<home>/.config/agent-mail/wake.json' --client claude-code --folder '<home>/project'
```

It prints how many items wait, names a mail channel that could not be counted, or says why the mail cannot be
counted at all. It does not look at what a session was already told or at the ceiling. It acknowledges nothing
and keeps no record of forced turns.

## When a turn is forced, and when not

- Never right after a forced turn (the client's `stop_hook_active`, also when it is missing or unclear).
- Only for mail the session was not told of before. Acknowledging some of it does not repeat the text.
- At most 6 an hour and 20 a day for one agent, all its sessions together.
- Not when something is in doubt: the input, `wake.json`, the settings script (a cached document is not
  enough), the state of the hook, or a list of handled mail that cannot be read at all. A single line of that
  list that cannot be read is logged and named by `check`, and the mail is counted as `agent-mail inbox` would
  show it.
- Claude Code is also asked to start the mail waiter when none runs. Codex is not: a waiter would hold its turn.

These rules bound the turns the hook forces. They do not bound the turns that background waiters start, nor
what one turn does.

**Every session in a bound folder is that agent**, also a second one, or a script that runs `claude -p` there.
Set `AGENT_MAIL_HOOK=off` in its environment to keep it from taking the mail. This is the only variable the hook
reads.

## Limits

| What | Limit |
|---|---|
| forced turns of one agent | 6 an hour, 20 a day |
| the whole program | 3 seconds; then it ends with status 0 and says nothing |
| after that, to record and say a forced turn | 1 s; about 4.5 seconds is the longest a turn is held |
| the settings script | 0.8 s |
| one mail channel | 1.2 s |
| input, state | 1 MiB each |
| ledger of handled mail | 4 MiB |
| mailbox file | 8 MiB |
| `wake.json` | 256 KiB |
| state of a session | removed after 14 days |

There are no settings for them. Only the first page of a `commline` inbox is counted, oldest first: a first page
full of messages that are not acknowledged, handled or not, hides a new one.

A mailbox whose read position (`seen`) cannot be used counts as nothing, where `agent-mail inbox` would show
every entry again.

## Files and exit status

`wake.json` has mode 0600 and is read only when it and its folder belong to you and nobody else can write them.
State is kept in `hook/` below the agent's state folder.

Why a turn was not forced is written to `hook-events.jsonl` beside `wake.json`, with the name of the agent once
it is known: one line for one cause in an hour. Look there first. The ceiling is written to the agent's
`events.jsonl`, which also has what the mail channels and the settings script report.

`stop` always exits 0, except for a wrong command line, which is 1. It never exits 2.

## Remove

Delete the entry from the client's configuration, then:

```bash
'<home>/Library/Application Support/agent-mail/bin/mail-hook' unbind --config '<home>/.config/agent-mail/wake.json' --client claude-code --folder '<home>/project'
```

## Manual check before a release

Per client and version, by a person, in a project folder that holds nothing of value:

1. Bind the folder to a test agent and add the entry. Trust the folder or the hook.
2. Send the agent a message. End a turn: exactly one more turn starts, with the text above.
3. End the next turn: nothing happens.
4. Codex: the hook can write its state and reach the service while the client's sandbox is on.
5. Claude Code: with `~/.claude/settings.json` holding the entry, an importing client (Cursor, Devin) does not
   get a forced turn.
6. `AGENT_MAIL_HOOK=off claude -p 'hello'` in the folder takes nothing.
7. After `cd` into a subfolder of the bound folder, the hook does not fire and says so in `hook-events.jsonl`.
