# CommunicationLine 0.4.0 (in preparation)

This page lists what the 0.4 line adds so far. It is not a release yet: `commline --version` prints the version of the
last release.

## Read this first

- **The store goes from schema 11 to 12** when the new service starts. There is no way back on the same store: an
  older service refuses a newer schema. Make a copy with the SQLite backup command before you upgrade, and see
  [the way back](install.md#going-back-to-the-previous-release).
- **`commline` and `commline-service` are upgraded together.** `commline install` does both.

## New

- **[PROMPT.md](../PROMPT.md)** is what you give your AI agent to set mail up: one list of questions, then the
  `setup` commands, with every question of theirs answered by you. [AGENTS.md](../AGENTS.md) is the guide for agents.
- **`commline setup discover`** says what is already set up on a machine: the version of macOS, commline, the mail
  kit, five clients' instruction files and mailbox files. It writes nothing. See [setup](setup.md).
- **`commline setup plan`** turns the answers of a setup into a plan: the commands, the files they write, and every
  new right to read or to send. It changes nothing but the plan file. New exit statuses 13 (`answers_refused`) and
  14 (`plan_checks_failed`). See [setup](setup.md#setup-plan).
- **`commline setup apply --plan <file>`** runs a plan in your terminal. It makes the plan again from its answers, shows
  every step, right and file, asks once, and runs only that. The mail steps run through the new
  `mail-settings apply`, which asks once more. A run that stopped goes on when the command is run again. A plan for
  commline also installs the service, makes the agents, grants and send rules, and puts them into the mail settings. New exit statuses 15
  (`apply_refused`) and 16 (`apply_incomplete`). See [setup](setup.md#setup-apply).
- **`commline setup link --plan <file>`** adds one short mail section to the instruction file of each agent that names
  one, after the plan was applied: it shows every line, asks once in your terminal and writes nothing else. `--print`
  writes nothing and prints what to paste. See [setup](setup.md#setup-link).
- **`commline setup doctor`** says whether mail reaches every agent `setup` made, and for each problem what to run. It
  changes nothing; `--round-trip` sends one test message to each agent after one question. New exit status 18
  (`problems_found`). See [setup](setup.md#setup-doctor).
- **The hook** for an agent whose answers ask for it (`"hook": true`): `setup link` binds it and adds the entry to
  Claude Code's, Codex's or Copilot CLI's file, `setup undo` takes both back. See [setup](setup.md#the-hook).
- **`mail-hook unbind`** with the agent named removes only an equal binding, and the same `bind` again succeeds.
- **`commline setup undo`** takes back what apply and link made of one plan: the added sections, the mail settings
  entries, grants and rules, the agents (disabled, never deleted), their command files and an empty mailbox it made.
  The programs stay; `commline uninstall` removes them. It shows one list and asks once. Exit status 17 (`undo_kept`) says that
  it kept something and names it. See [setup](setup.md#setup-undo).
- **`mail-settings init`, `add-agent` and `remove-agent`** make the settings file and put agents into it, so no
  JSON is written by hand. `add-agent` looks before it writes; `remove-agent` does not remove an agent whose mail
  waits, and leaves its files. See [the switch kit](agent-mail/kit.md#mail-settings-init).
- **`commline events`** prints what changed in the mail an agent may read, one JSON line per event, with
  `--follow` as it happens. See [events](events.md).
- **Two settings** cap the runs that follow: `limits.followers.principal` (2) and `limits.followers.global` (16).
  A request past a cap is refused with `too_many_followers`.
- **A new error**, `position_unknown`, answers an `--after` position above any the store ever gave.
- **An address book across families.** An agent of the master file may list `contacts`: agents of other families that
  it may write to. `mail-settings contact add|remove <agent> <target>` edits the list, `agent-mail send --to` takes
  `family/name` (a bare name still works when only one peer has it), and a peer is printed with its family. A
  contact is one way and is reached through commline; the owner rule of the service stays family-wide. See
  [the switch kit](agent-mail/kit.md#the-address-book-across-families).
- **`health`, `whoami` and the principal list count a following run as listening**, like a parked `wait`.

## Changed

- `send --body-file` and the body of `agent-mail send` keep a leading byte order mark in the body, byte for byte.

- **Notifications come from `commline.app`**, assembled and signed on your Mac by `commline install`, not from
  Script Editor. Run `commline mail-wake enable` in a terminal once and allow them; until then `mail-wake` shows
  nothing and `mail-wake status` says so. A click opens a window with who has mail. A notice that macOS does not
  show no longer counts as told. See [wake](agent-mail/wake.md#the-notification-program).
- The titles of notifications carry the news ("ann has 3 unhandled mails"); with hidden previews they carry counts
  only. `mail-wake status` says what macOS allows.

## Measured

On a store made of messages of 1 KB with two recipients each, half of them acknowledged by one of the two, read by
`commline events --json` from the start to `caught_up`, with an optimised build of both programs:

| Messages | Event lines | Time to `caught_up` | Memory of the service after the run |
|---|---|---|---|
| 10 000 | 15 001 | 2.8 s | 26 MB |
| 100 000 | 150 001 | 27 s | 28 MB |

Upgrading a store of schema 11 with 100 000 messages and 200 000 deliveries (189 MB) to schema 12: the service answers
0.44 s after its start and the database file grows by 10 MB. Every message keeps its place before the acknowledgements
of it, the messages stay in order, and the integrity check of the database passes.

The history comes page by page, so the first line is there at once and the service does not grow with the history.
