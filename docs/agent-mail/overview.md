# Mail for agents: what each client gets, and what you do by hand

Three things keep an agent from missing mail. This page says which client gets which, and what a person has to do
by hand in 0.3: no program of this project writes the configuration of an agent client or makes the settings file.
The rules of each live on the page it links; they are not repeated here.

| Thing | What it does | Page |
|---|---|---|
| **Presence** | Tells `commline` whether a session is open and busy, so `health` shows whether mail will be seen | [hooks.md](hooks.md#what-is-reported-and-to-whom) |
| **Hook** | At the end of a turn, when mail waits that the agent has not been told of, makes the client take one more turn that names the command to read it | [hooks.md](hooks.md) |
| **Notification** | Tells you, the person, that mail waits for an agent that nobody reaches | [wake.md](wake.md) |

## Per client

| Client | Hook at the end of a turn | Presence | What you do by hand |
|---|---|---|---|
| Claude Code | yes | yes, for an agent with a `commline` channel | bind a folder, add the entry to `.claude/settings.json` |
| Codex | yes | yes, for an agent with a `commline` channel | bind a folder, add the entry to the client's hook file |
| Qwen Code | yes | no | bind a folder, add the entry |
| Copilot CLI | yes | no | bind a folder, add the entry |

Each step, with the text to paste for each client, is on [the hook page](hooks.md#1-bind-a-folder-to-an-agent). None
of the four is checked by hand yet, and the page says so. A file-only agent sends no presence, whatever the client.

## What you do by hand, in order

The [setup commands](../setup.md) do steps 1 and 2 from a list of answers.

1. Make the settings file, `~/.config/agent-mail/agents_settings.json`, with `mail-settings init` and `add-agent`
   ([kit](kit.md#mail-settings-init)). Every mail program needs it, and so does `mail-wake`.
   [Getting started](../getting-started.md) has a complete one for each way, and
   [the kit page](kit.md#the-master-file) lists every field.
2. For an agent with the hook: bind its folder and add the entry to the client ([hooks](hooks.md)).
3. For the notification: `commline mail-wake enable`, then `mail-wake status` ([wake](wake.md#start-and-stop)).

What a notification shows on a locked screen is on [the trust page](../trust-model.md#what-stands-on-the-lock-screen).
