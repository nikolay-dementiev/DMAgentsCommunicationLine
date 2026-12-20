# CommunicationLine 0.4.0 (in preparation)

This page lists what the 0.4 line adds so far. It is not a release yet: `commline --version` prints the version of the
last release.

## Read this first

- **The store goes from schema 11 to 12** when the new service starts. There is no way back on the same store: an
  older service refuses a newer schema. Make a copy with the SQLite backup command before you upgrade, and see
  [the way back](install.md#going-back-to-the-previous-release).
- **`commline` and `commline-service` are upgraded together.** `commline install` does both.

## New

- **`commline events`** prints what changed in the mail an agent may read, one JSON line per event, with
  `--follow` as it happens. See [events](events.md).
- **Two settings** cap the runs that follow: `limits.followers.principal` (2) and `limits.followers.global` (16).
  A request past a cap is refused with `too_many_followers`.
- **A new error**, `position_unknown`, answers an `--after` position above any the store ever gave.
- **`health`, `whoami` and the principal list count a following run as listening**, like a parked `wait`.

## Changed

- `send --body-file` keeps a leading byte order mark of the file in the body, byte for byte.
