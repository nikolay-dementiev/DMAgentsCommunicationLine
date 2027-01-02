# `mail-hook`: an agent is told of mail when its turn ends

`mail-hook` is a program that a client runs when a turn of the agent ends. If mail for that agent waits and
the agent has not been told of it yet, the client takes one more turn with a fixed text that names the command
to read the mail. The text never holds anything that came with the mail.

It also tells `commline` what the session is doing (see [What is reported](#what-is-reported-and-to-whom)), so
a sender can see in `health` that mail will be shown when the turn ends.

It does nothing until a client's configuration has its entry and a folder is bound to an agent. `commline setup
link` does both for an agent whose answers ask for it, after one question, and `setup undo` takes them back (see
[setup](../setup.md#the-hook)); nothing else of this project writes a client's configuration.

What was run with each client, sending and reading included, is in [the table of clients](../clients.md).

| Client | State |
|---|---|
| Claude Code | 2.1.357, 2027-01-02, `claude -p`: at turn end the agent was told, then read and acknowledged. The waiter and the terminal interface are not checked |
| Codex | 0.160.0, 2027-01-02, `codex exec` with its sandbox and the rule of [setup](../setup.md#codex-and-its-sandbox): at turn end the agent was told, then read and acknowledged. The hook ran with trust skipped for the run: trust through `/hooks`, the terminal interface, the desktop app and waking an idle session are not checked |
| Qwen Code | not checked by hand yet |
| Copilot CLI | 1.0.129, 2027-01-02, `copilot -p`, with the hook in the project's `.github/hooks/` and a temporary client home: at turn end the agent was told and listed its mail. The personal hook file of this page was not run |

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
another name. It refuses `/`, your home folder and a different second entry for one client and folder.

## 2. Add the entry to the client

Each client gets the end of a turn (`stop`) and the events that report what the session is doing
(`session-start`, `prompt`, `session-end`); Claude Code and Codex also get `turn-ended` for a turn that ends
without a stop (an interrupt, and for Claude Code a failure of the service). Only `stop` prints anything, and only when it forces a turn. The `timeout` of each entry is the
client's own limit for it, in seconds (Copilot CLI: `timeoutSec`); the program ends by itself after 3 seconds.

### Claude Code

In `.claude/settings.json` of the project, or in `~/.claude/settings.json`:

```json
{
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "<home>/Library/Application Support/agent-mail/bin/mail-hook",
            "args": [
              "session-start",
              "--client",
              "claude-code",
              "--config",
              "<home>/.config/agent-mail/wake.json"
            ],
            "timeout": 5
          }
        ]
      }
    ],
    "UserPromptSubmit": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "<home>/Library/Application Support/agent-mail/bin/mail-hook",
            "args": [
              "prompt",
              "--client",
              "claude-code",
              "--config",
              "<home>/.config/agent-mail/wake.json"
            ],
            "timeout": 5
          }
        ]
      }
    ],
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "<home>/Library/Application Support/agent-mail/bin/mail-hook",
            "args": [
              "stop",
              "--client",
              "claude-code",
              "--config",
              "<home>/.config/agent-mail/wake.json"
            ],
            "timeout": 10
          }
        ]
      }
    ],
    "SessionEnd": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "<home>/Library/Application Support/agent-mail/bin/mail-hook",
            "args": [
              "session-end",
              "--client",
              "claude-code",
              "--config",
              "<home>/.config/agent-mail/wake.json"
            ],
            "timeout": 2
          }
        ]
      }
    ],
    "Interrupt": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "<home>/Library/Application Support/agent-mail/bin/mail-hook",
            "args": [
              "turn-ended",
              "--client",
              "claude-code",
              "--config",
              "<home>/.config/agent-mail/wake.json"
            ],
            "timeout": 2
          }
        ]
      }
    ],
    "StopFailure": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "<home>/Library/Application Support/agent-mail/bin/mail-hook",
            "args": [
              "turn-ended",
              "--client",
              "claude-code",
              "--config",
              "<home>/.config/agent-mail/wake.json"
            ],
            "timeout": 2
          }
        ]
      }
    ]
  }
}
```

With `args` no shell is involved, so spaces need no quoting. Interactive sessions run hooks only after the
folder is trusted; `claude -p` and SDK sessions do not ask. A `SessionEnd` hook has a short budget of its own
(1.5 seconds by the page read on 2026-12-19, read again before a release), so its entry says 2 and the report
there takes at most 0.5 seconds. `Interrupt` and `StopFailure` are the events "when an interrupt ends the turn"
(from version 2.1.335) and "instead of Stop when the turn ends due to an API error", read on 2026-12-19; an older
client does not send them.

Other programs, among them Cursor and Devin, may run the hooks of `~/.claude/settings.json` too. `mail-hook`
ignores input that names them, but that is not a proof: put the entry in the project's settings if you use
such a program.

### Codex

In `~/.codex/hooks.json` (or `$CODEX_HOME/hooks.json`):

```json
{
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "'<home>/Library/Application Support/agent-mail/bin/mail-hook' session-start --client codex --config '<home>/.config/agent-mail/wake.json'",
            "timeout": 5
          }
        ]
      }
    ],
    "UserPromptSubmit": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "'<home>/Library/Application Support/agent-mail/bin/mail-hook' prompt --client codex --config '<home>/.config/agent-mail/wake.json'",
            "timeout": 5
          }
        ]
      }
    ],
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
    ],
    "SessionEnd": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "'<home>/Library/Application Support/agent-mail/bin/mail-hook' session-end --client codex --config '<home>/.config/agent-mail/wake.json'",
            "timeout": 2
          }
        ]
      }
    ],
    "Interrupt": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "'<home>/Library/Application Support/agent-mail/bin/mail-hook' turn-ended --client codex --config '<home>/.config/agent-mail/wake.json'",
            "timeout": 2
          }
        ]
      }
    ]
  }
}
```

The hook itself runs outside the sandbox of Codex, but the commands its text asks for run inside it, where the
connection to the commline service is blocked. For a commline agent, bind with `--agent-entry <program>` to name the
program the text tells the agent to use (a path that needs no quotes, since Codex applies no rule to a quoted program),
and give Codex a rule that lets it run; `commline setup link` does both
(see [Codex and its sandbox](../setup.md#codex-and-its-sandbox)).

Codex skips a hook until you trust it with `/hooks`, and again after it changes. `SessionEnd` has 1 second by
default and allows at most 3 seconds (checked again on 2026-12-19), so its entry says 2; `Interrupt` has the same limits, so the same 2.

### Qwen Code

In `~/.qwen/settings.json` (or `.qwen/settings.json` of the project), as read on 2026-12-19 on the hooks page of the
documentation at `qwenlm.github.io/qwen-code-docs`:

```json
{
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "<home>/Library/Application Support/agent-mail/bin/mail-hook",
            "args": [
              "session-start",
              "--client",
              "qwen-code",
              "--config",
              "<home>/.config/agent-mail/wake.json"
            ],
            "timeout": 5
          }
        ]
      }
    ],
    "UserPromptSubmit": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "<home>/Library/Application Support/agent-mail/bin/mail-hook",
            "args": [
              "prompt",
              "--client",
              "qwen-code",
              "--config",
              "<home>/.config/agent-mail/wake.json"
            ],
            "timeout": 5
          }
        ]
      }
    ],
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "<home>/Library/Application Support/agent-mail/bin/mail-hook",
            "args": [
              "stop",
              "--client",
              "qwen-code",
              "--config",
              "<home>/.config/agent-mail/wake.json"
            ],
            "timeout": 10
          }
        ]
      }
    ],
    "SessionEnd": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "<home>/Library/Application Support/agent-mail/bin/mail-hook",
            "args": [
              "session-end",
              "--client",
              "qwen-code",
              "--config",
              "<home>/.config/agent-mail/wake.json"
            ],
            "timeout": 2
          }
        ]
      }
    ]
  }
}
```

The input has `session_id`, `cwd`, `hook_event_name` and, on `Stop`, `stop_hook_active`; the answer that asks for
one more turn is the same as for Claude Code, and the client ends the loop after 8 such requests by default.
The page names no timeout for `SessionEnd`.

### Copilot CLI

In `~/.copilot/hooks/agent-mail.json`, as read on 2026-12-19 at
`docs.github.com/en/copilot/reference/hooks-reference`:

```json
{
  "version": 1,
  "hooks": {
    "sessionStart": [
      {
        "type": "command",
        "bash": "'<home>/Library/Application Support/agent-mail/bin/mail-hook' session-start --client copilot-cli --config '<home>/.config/agent-mail/wake.json'",
        "timeoutSec": 5
      }
    ],
    "userPromptSubmitted": [
      {
        "type": "command",
        "bash": "'<home>/Library/Application Support/agent-mail/bin/mail-hook' prompt --client copilot-cli --config '<home>/.config/agent-mail/wake.json'",
        "timeoutSec": 5
      }
    ],
    "agentStop": [
      {
        "type": "command",
        "bash": "'<home>/Library/Application Support/agent-mail/bin/mail-hook' stop --client copilot-cli --config '<home>/.config/agent-mail/wake.json'",
        "timeoutSec": 10
      }
    ],
    "sessionEnd": [
      {
        "type": "command",
        "bash": "'<home>/Library/Application Support/agent-mail/bin/mail-hook' session-end --client copilot-cli --config '<home>/.config/agent-mail/wake.json'",
        "timeoutSec": 5
      }
    ]
  }
}
```

The input of this format has `sessionId` and `cwd` and, on `agentStop`, `stop_hook_active`; it has no event
name. Exit code 2 only warns there, so the program never relies on it. The client ends the loop after 8 forced
turns.

### What the two newer clients do not get

Neither page names the executable of the client, and a plain `node` process cannot be told from another one by
its path. So Qwen Code and Copilot CLI get the mail check at the end of a turn, and **no presence**: nothing
is reported for them, and `health` shows `none` for their sessions. The same holds for any client whose
process cannot be identified.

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

## What is reported, and to whom

Only an agent that has a `commline` channel is reported: an agent bound with `--name`, or an agent of the mail
programs whose settings give it one. A file-only agent sends nothing.

| Event | Reported as |
|---|---|
| `session-start` | open, idle; nothing when its `source` says the context was compacted (the turn goes on) |
| `prompt` | open, busy |
| `stop` | open, idle; open, busy when this run forces a turn |
| `session-end` | ended, idle |
| `turn-ended` (`Interrupt`, `StopFailure`) | open, idle |

The coverage is always `turn_end`, and a report never asks to be notified: nothing in this release notifies, and
that request would hide mail that waits. The prompt of the person and the text of the session are never read,
stored, logged or passed to `commline`; only the session id, the folder and the client's name are used.

An open report needs the process of the client: the program walks up at most 12 parents and takes a process
only by one of a closed list of shapes of its executable path, never by arguments: for Claude Code the whole
last name `claude` (the desktop program) or `claude.exe` (the npm package), or the last three parts
`claude/versions/<one part>` (the native installer); for Codex the whole last name `codex` (the Homebrew cask and
the program inside the npm package). `x/versions/2.1.0`, `claude/versions` alone and `claude/versions/2.1.0/helper`
are not taken. When none is found, no open report is sent and `hook-events.jsonl` says so once an hour.

A report that fails, is refused or runs out of its 0.5 seconds is logged once an hour and changes neither the
answer nor the exit status; the forced turn is the same. Known limits: a turn reported busy that never ends with a
stop (the client is killed, a client older than the `Interrupt` and `StopFailure` events, a stop whose input cannot be
read or whose deadline passed, or a turn that started in the bound folder and stops in a subfolder of it, whose
mail is not checked either) counts as busy while the client runs. For an agent of the mail
programs, each `session-start` and `prompt` runs the settings script (up to 0.8 s) before the report, so a
prompt of such a session waits for it; an agent bound with `--name` needs no script. The log says
`presence is not supported for this client` for a client whose process cannot be identified.

## Limits

| What | Limit |
|---|---|
| forced turns of one agent | 6 an hour, 20 a day |
| the whole program | 3 seconds; then it ends with status 0 and says nothing |
| after that, to record and say a forced turn | 1 s; about 4.5 seconds is the longest a turn is held |
| the settings script | 0.8 s |
| one mail channel | 1.2 s |
| one presence report | 0.5 s |
| the settings script and each channel for `bind` and `check`, which a person waits for | 10 s |
| parents looked at for the client | 12 |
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

`wake.json` also holds the `notifications` field of [mail-wake](wake.md) (pauses and the `detail` setting). `mail-hook`
keeps it as it is when it writes a binding, and a `notifications` field that cannot be read never stops `mail-hook`.

Why a turn was not forced is written to `hook-events.jsonl` beside `wake.json`, with the name of the agent once
it is known: one line for one cause in an hour. Look there first. The ceiling is written to the agent's
`events.jsonl`, which also has what the mail channels and the settings script report.

Every event always exits 0, except for a wrong command line, which is 1. It never exits 2.

## Where a client turns hooks off

`setup link` looks before it writes and refuses with `hooks_off` or `hook_managed`. Read on 2026-12-22; no page named a
minimum client version for hooks or for `args`.

Claude Code ([hooks](https://code.claude.com/docs/en/hooks), [settings](https://code.claude.com/docs/en/settings),
[managed settings](https://code.claude.com/docs/en/managed-settings)): `disableAllHooks` in the user's, the project's
or the local settings, and managed settings, which may allow managed hooks only (`allowManagedHooksOnly`). On a Mac
they are `managed-settings.json` and `managed-settings.d/` in the folder `ClaudeCode` of the system's Application
Support, a `com.anthropic.claudecode` profile of a device manager, or settings a server pushes.

Codex ([hooks](https://learn.chatgpt.com/docs/hooks),
[configuration](https://learn.chatgpt.com/docs/config-file/config-reference)): `[features] hooks = false` in
`config.toml` (`codex_hooks` is the older name), and in `requirements.toml`, which may also allow managed hooks only.
Codex also runs a hook only after you trust it with `/hooks`.

Not checked, and said on the screen of `setup link`: settings a server pushes, and a `requirements.toml`, whose place
on a Mac the pages do not give.

## Remove

Delete the entry from the client's configuration, then:

```bash
'<home>/Library/Application Support/agent-mail/bin/mail-hook' unbind --config '<home>/.config/agent-mail/wake.json' --client claude-code --folder '<home>/project'
```

With the agent named as for `bind` (`--as`, or `--name --store --token-file --commline`), `unbind` removes the entry only
when it binds exactly that agent; another agent's entry stays and the command fails. A `bind` of an entry that is there
already, the same in every part, succeeds and writes nothing new.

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
8. Presence, Claude Code and Codex, with a `commline` agent: start a session, send a prompt, end the turn, end the
   session. After each, `health` for the agent shows `turn_end` only while a turn runs, and `none` after the
   session ends.
9. Presence with the entry removed from one client, or with `commline` stopped: the turns and the forced turn are
   the same, and `hook-events.jsonl` has one `not reported` line.
10. Qwen Code and Copilot CLI: the mail check at the end of a turn forces one turn and no more; `health` shows `none`.
