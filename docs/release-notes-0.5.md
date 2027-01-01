# CommunicationLine 0.5.0

Version 0.5 can wake an agent session that is open and silent when mail waits for it. It is off until you switch it
on, for one agent at a time. `commline --version` and `commline-service --version` print `0.5.0`. This page is for a
reader who has 0.4.0 or nothing.

## Read this first

- **`commline install` moves the store from schema 12 to 14.** There is no way back to 0.4.0 on the same store: a
  0.4.0 service refuses a newer schema. Make a copy with the SQLite backup command before you upgrade.
- **Going back to 0.4.0** takes this order: `commline autostart disable --all`, then `commline uninstall`, then put
  the copy of the store in place, then install 0.4.0. See
  [the way back](install.md#going-back-to-the-previous-release): everything after the copy is lost.
- **Upgrading changes nothing about waking.** Nobody is woken until you run `commline autostart enable`.

## New

- **[Waking an open session](waking.md)** (Claude Code only). When a letter waits and the session of the agent is
  open and silent, commline puts one fixed line into it. It waits for about 2 minutes of silence first, and a letter
  waits at least 1 minute. Nothing about the mail is in the line, and a closed session is never opened.
  - `commline autostart enable` shows who can wake the agent, how often at most and what that means for your plan,
    and does nothing until you type `yes` in your terminal.
  - `autostart status`, `state` and `log` say what happens and why. `setup doctor` looks for what keeps it from
    working.
  - **To stop:** `commline autostart stop` refuses every start at once and keeps your setup; `resume` lifts it.
    `autostart disable --agent …` or `--all` takes back what `enable` made.
- **A new program, `commline-starter`**, runs as the LaunchAgent `com.commline.starter` while an agent is switched
  on. The last `disable`, and `commline uninstall`, end it.
- **Rights to start** by hand: `autostart allow`, `disallow` and `rights`.

## Limits of waking

- The way a session is woken is **not documented by the vendor** of the client and can end with an update. Then the
  mail waits and `autostart status` says why.
- Each wake is a turn of your session. It takes from the limit of your plan, or is billed when usage credits are on.
- commline limits how often it wakes, per agent and in all, over 5 hours and 7 days, and how far a chain of letters
  goes. These are weights for admission, not a ceiling for a bill.
- A session is not woken while a program it started still runs in the background, while it runs without permission
  checks, or when the agent has two open sessions. [The page](waking.md#when-it-stays-silent) has the list.
- A woken session works with the permissions you gave it, and nobody watches.
  [The trust model](trust-model.md#waking) says what that and the files of waking give away.

## Changed

- `mail-wake` keeps a notice back while a session is about to be woken, and `mail-status` shows the state of waking.
- `autostart rights` and `grant list` can be long, and are read from the service in pages. A client of the service
  that asks as before gets the whole list.

## Fixed

- A followed `events` run takes its place from its first request, so a run past the limit is refused before its
  first line. It gives the place back when a signal or a failure ends it.
- The commands that `install` and `setup` print name the home they are about, quoted where a shell needs it.
- `setup link` judges a path by the links a person made, not by its spelling, and no longer reports a cursor that a
  new agent cannot have yet.
- `mail-wake` removes only files that it can have written.

## Other limits

The limits of [0.4.0](release-notes-0.4.md#known-limits) hold, except that an open session can now be woken.

## Not in this release

Starting a closed session by itself: `mail-wake` tells you, and you open the session. Waking other clients than
Claude Code.
