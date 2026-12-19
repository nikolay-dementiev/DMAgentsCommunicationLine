# Exit codes

One page for every program. A script tests the number, never the text. Each section is the whole table of one
program; where a program has a page of its own, the page says more about when a code is used. A failure is never 0.

The tables are checked against the code by a test: a code that is added to a program and not to its table fails
the build.

## commline

The same table for every command that talks to the service. Details: [cli.md](cli.md#exit-statuses).

| Status | Name | Meaning |
|---|---|---|
| 0 | success | The operation succeeded; for `wait`, mail is pending |
| 1 | failure | The service failed in a way it did not name, or `commline` failed |
| 2 | usage | The command line is wrong. Nothing was sent |
| 3 | unreachable | Nothing is listening on the socket |
| 4 | authentication | The token is missing, unknown, revoked or disabled |
| 5 | permission | The token is valid but the operation is not allowed for it |
| 6 | not found | The thing asked for does not exist |
| 7 | invalid input | A value the service refused |
| 8 | protocol | The answer on the socket was not a valid answer, or the request was not valid |
| 9 | timed out | `wait` ended without mail |
| 10 | token input | The token file is missing, unreadable, not private or empty, or no token was supplied |
| 11 | not installed | `wait --until-mail` found no store folder |
| 12 | files differ | `agent check` found a file that differs, is missing or cannot be read |

`install`, `uninstall`, `owner recover`, `mail-wake enable` and `mail-wake disable` use 0 (done), 1 (failed, with
the reason on standard error) and 2 (usage error), see [install.md](install.md#exit-statuses).
`family migrate` uses the table above, see [cli.md](cli.md#family-migrate).

## commline-service

Started by launchd, not by a person. Details: [service.md](service.md).

| Status | Meaning |
|---|---|
| 0 | Stopped cleanly (SIGTERM or SIGINT) |
| 1 | Could not start |
| 2 | Usage error |
| 3 | Another service already runs on this store |

## agent-mail

The facade. Details: [interface.md](agent-mail/interface.md#exit-statuses).

| Status | Meaning |
|---|---|
| 0 | Done |
| 1 | Failed |
| 2 | The command line is wrong; nothing was done |
| 3 | Delivered or handled, but not on every channel it should have reached |
| 4 | A read completed from the channels that answered while another is degraded |
| 5 | `wait` ended because a channel failed |
| 6 | `wait`: another waiter of this agent is running |

## mail-settings, mail-flip, mail-status, mail-retire

The switch kit. Its `3` is not the facade's `3`. Details: [kit.md](agent-mail/kit.md#exit-statuses).

| Status | Meaning |
|---|---|
| 0 | Done (or already so) |
| 1 | Failed, or a change that was written and then undone |
| 2 | Usage error |
| 3 | Refused, nothing changed |
| 4 | `mail-status` only: something is degraded or a finding was made |

## mail-wake

Details: [wake.md](agent-mail/wake.md). `mail-wake run` ends with 0 when it is stopped by a signal or replaced by a
newer copy of itself.

| Status | Meaning |
|---|---|
| 0 | Done |
| 1 | Failed |
| 2 | Usage error (nothing was changed) |
| 3 | Refused (for example a `notifications` field of `wake.json` that cannot be read is left as it is) |

## mail-hook

Details: [hooks.md](agent-mail/hooks.md#files-and-exit-status).

| Status | Meaning |
|---|---|
| 0 | Every client event, always: a hook never fails a turn |
| 1 | A wrong command line, or a failed `bind`, `unbind` or other command a person runs |
