# CommunicationLine 0.3.0

Version 0.3 brings the mail programs and the first way to tell a person that mail waits. `commline --version`
and `commline-service --version` print `0.3.0`. This page is for a reader who has 0.2.0 or nothing.

## Read this first

- **The store goes from schema 10 to 11** when the new service starts. There is no way back to 0.2.0 on the same
  store: a 0.2.0 service refuses a newer schema and leaves the file as it is. Make a copy with the SQLite backup
  command before you upgrade, and see [the way back](install.md#going-back-to-the-previous-release): everything
  after the copy is lost.
- **`commline` and `commline-service` are upgraded together.** `commline install` of this release does both.
- **A downgrade needs `commline uninstall` of this release first.** 0.2.0 placed no mail programs and knows
  nothing of their manifest, so it would neither replace nor remove them. The uninstall removes them and keeps
  your data.
- A store that a development build of 0.3 made before this release, with an earlier form of schema 11, is
  refused with an error that names the table. Move it away to start a new store.

## New

- **The mail programs come with `commline install`**, or alone with `commline install --mail-only`, which asks
  launchd nothing: `agent-mail`, `mail-settings`, `mail-flip`, `mail-status`, `mail-retire`, `mail-hook` and
  `mail-wake`. See [install](install.md).
- **`mail-hook`** tells an agent of its mail when a turn ends. Four clients are supported (Claude Code, Codex,
  Qwen Code, Copilot CLI); two of them also report presence. See [hooks](agent-mail/hooks.md) and
  [the overview](agent-mail/overview.md).
- **`mail-wake`** shows a macOS notification when mail waits for an agent that nobody reaches. It is off until
  `commline mail-wake enable`. See [wake](agent-mail/wake.md).
- **`reach`** in `health`, in the principal list and in `mail-status`: how mail reaches an agent now, and why
  not when nothing does. See [health](health.md#reach).
- **Pages for a new reader:** [getting started](getting-started.md) from an empty home folder to a message
  read, [the trust model](trust-model.md), [the exit codes of every program](exit-codes.md).
- **The MIT licence**, in `LICENSE`.

## Changed

- A new family, name or role must not contain `@` or `$`; the refusal names the character.
- An interrupted `family migrate` undoes what it did while it creates the agents and names the grants it
  removed; what it leaves in the proof step is in [migration](migration.md#when-a-run-is-interrupted).
- Two limits of 0.2.0 are closed. A message sent on both channels to a reader that is not a peer of the sender is
  one item, for entries written by this release; older entries stay two items. Stale settings no longer stop a
  `resend`: only the write to the file mailbox is refused.
- `commline` keeps its exit status when standard error is closed or cannot be written.
- `mail-wake status --json` gives `null` for `running` when a file it keeps cannot be read, instead of saying the program is stopped.

## Known limits

- None of the four clients was run by hand for this release; the entries follow each client's documentation.
  A page that says "not checked by hand yet" means it.
- A turn that never ends with one of the events a client sends keeps its session shown as busy.
- Only the first page of a `commline` inbox is counted by `mail-hook`.
- A closed session with no hook is announced by `mail-wake` up to 30 minutes late. A notification that macOS
  refuses counts as told; a reminder follows.
- For a message that two channels carry, `tag` and `subject` come from the file copy, and a difference marks the
  item as a conflict. Access control lists are not read when files are checked.
- The settings file of the mail programs is written by hand. The rights of a file mailbox are those you give it;
  [getting started](getting-started.md) makes its folder private.

## Not in this release

A command that makes the settings file, setup led by an agent, starting a closed session, and an event command.
