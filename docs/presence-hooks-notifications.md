# Presence, hooks and notifications

Three things keep an agent from missing mail when no one is looking. This page says what each is and what a person
has to do by hand in 0.3. No program of this project writes the configuration of an agent client, so everything in
the last column is yours to do.

| What | It does | Program | What you do by hand |
|---|---|---|---|
| **Presence** | Tells `commline` whether a session is open and busy, so `health` shows whether mail will be seen | `mail-hook`, the events of a client | Bind a folder, add the client entries |
| **Hook** | When a turn ends and mail waits that the agent has not been told of, takes one more turn with a fixed text that names the command to read it | `mail-hook` | The same two steps |
| **Notification** | Tells you, the person, that mail waits for an agent that nobody reaches | `mail-wake` | Write the settings file, enable the login item |

## Presence and hook: one program, two steps

`mail-hook` does nothing until both steps are done, in this order.

1. **Bind a folder to an agent.** A session is the agent of the folder it runs in, and only of that folder.

   ```
   mail-hook bind --config <home>/.config/agent-mail/wake.json --client claude-code --folder <home>/project --as builder
   ```

   An agent that has only `commline` is bound with `--name` and its store and token file instead of `--as`.
   `bind` asks the agent's mail first and writes nothing when it does not answer.

2. **Add the entry to the client's configuration.** The text to paste is given for each client in
   [the hook page](agent-mail/hooks.md#2-add-the-entry-to-the-client): `.claude/settings.json` for Claude Code, and
   the files of Codex, Qwen Code and Copilot CLI.

Then check:

```
mail-hook check --config <home>/.config/agent-mail/wake.json --client claude-code --folder <home>/project
```

To remove, delete the entry from the client, then run `mail-hook unbind`.

## What each client gets

| Client | The mail check at the end of a turn | Presence in `health` | Checked by hand |
|---|---|---|---|
| Claude Code | yes | yes, for an agent with a `commline` channel | not yet |
| Codex | yes | yes, for an agent with a `commline` channel | not yet |
| Qwen Code | yes | no: the client's process cannot be identified | not yet |
| Copilot CLI | yes | no: the client's process cannot be identified | not yet |

A file-only agent sends no presence for any client. Claude Code is also asked to start the mail waiter when none
runs; Codex is not, because a waiter would hold its turn. Every session in a bound folder is that agent: set
`AGENT_MAIL_HOOK=off` in the environment of a session that must not take its mail.

## Notifications

`mail-wake` tells you by a macOS notification. It needs the settings file, which no program makes (see
[the two ways](two-ways.md)), and for a family on `commline` its observer token. Then:

```
commline mail-wake enable
mail-wake status
```

`enable` writes a login item and starts the program now and at every login; `commline mail-wake disable` removes
it. `mail-wake pause` and `mail-wake detail minimal` silence it or shorten what it says. The notification is shown
under the name of Script Editor, so allow Script Editor in System Settings, Notifications. What it shows on a locked
screen is on [the trust page](trust-model.md#what-stands-on-the-lock-screen). The whole program is described in
[the wake page](agent-mail/wake.md).

## Not in 0.3

A command that makes the settings file, setup led by an agent and the event command of 0.4 are not part of this
release.
