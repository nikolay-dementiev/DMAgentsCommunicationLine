# CommunicationLine 0.4.0

Version 0.4 lets your AI agent set mail up for you, with every decision left to you. `commline --version` and
`commline-service --version` print `0.4.0`. This page is for a reader who has 0.3.0 or nothing.

## Read this first

- **The store goes from schema 11 to 12** when the new service starts. There is no way back to 0.3.0 on the same
  store: a 0.3.0 service refuses a newer schema. Make a copy with the SQLite backup command before you upgrade, and
  see [the way back](install.md#going-back-to-the-previous-release): everything after the copy is lost.
- **`commline` and `commline-service` are upgraded together.** `commline install` does both.
- **Notifications now come from `commline.app`.** Run `commline mail-wake enable` in a terminal once and allow them.
  Until then `mail-wake` shows nothing, and `mail-wake status` says so.

## New

- **Give [PROMPT.md](../PROMPT.md) to your AI agent.** It asks you one list of questions and runs the `setup`
  commands. Every command that changes something asks you in your own terminal. [AGENTS.md](../AGENTS.md) is the
  guide for agents.
- **[`commline setup`](setup.md)**: `discover` says what is there, `plan` writes down every step, right and file,
  `apply` runs the plan after one question, `link` adds a short mail section to instruction files and, if you asked,
  a hook, `doctor` says whether mail reaches every agent, `undo` takes back what the run made and keeps the mail.
- **`mail-settings init`, `add-agent` and `remove-agent`** make the settings file, so no JSON is written by hand.
  See [the switch kit](agent-mail/kit.md#mail-settings-init).
- **[`commline events`](events.md)** prints what changed in the mail an agent may read, one JSON line per event.
- **Contacts across families** let an agent write to a named agent of another family, one way. See
  [the address book](agent-mail/kit.md#the-address-book-across-families).
- **`mail-hook unbind`** can remove one exact binding.

## Changed

- A click on a notification opens a window with who has mail. A notice that macOS does not show no longer counts
  as told. Titles say how much waits; with hidden previews they carry counts only. See
  [wake](agent-mail/wake.md#the-notification-program).
- `send --body-file` and the body of `agent-mail send` keep a leading byte order mark.
- `health`, `whoami` and the principal list count a running `events --follow` as listening.

## Known limits

- macOS 26 or newer. To build from source you need Swift 6.2 or newer.
- The ready build of the release page is not signed through Apple's developer program and not notarised. See
  [install](install.md#install-a-ready-build).
- `commline.app` is signed on your Mac for your Mac only; it is not notarised by Apple.
- `setup` adds hooks for Claude Code, Codex and Copilot CLI only. The hook entries follow each client's
  documentation; [the hook page](agent-mail/hooks.md) says which are not checked by hand yet.
- While `undo` keeps something, `doctor` calls the run partly undone, and running `undo` again keeps the same.
- A turn that never ends with one of the events a client sends keeps its session shown as busy.
- Only the first page of a `commline` inbox is counted by `mail-hook`.
- A closed session with no hook is announced by `mail-wake` up to 30 minutes late.
- At most two `events --follow` runs per agent, and 16 in all, by default.
- The database keeps agents apart by their keys. It does not protect against a program of your own account that
  reads the files, and mailbox files have no access control at all.

## Not in this release

Starting a closed session by itself: `mail-wake` tells you, and you open the session.
