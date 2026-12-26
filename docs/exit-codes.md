# Exit codes

One page for every program. A script tests the number, never the text. Each section is the whole table of one
program; where a program has a page of its own, the page says more about when a code is used. A failure is never 0.

The tables of `commline`, `commline-service`, `agent-mail` and the switch kit are checked against the code by a test: a
code added to one of those programs and not to its table fails the build. The tables of `mail-wake` and `mail-hook`
are checked against a list in the test, so a new code there needs that list changed too.

## commline

The same table for every command that talks to the service. It is stable.

| Status | Name | Meaning |
|---|---|---|
| 0 | success | The operation succeeded; for `wait`, mail is pending |
| 1 | failure | The service failed in a way it did not name (`internal`), or `commline` failed |
| 2 | usage | The command line is wrong. Nothing was sent |
| 3 | unreachable | Nothing is listening on the socket |
| 4 | authentication | `token_required`, `unknown_token`, `token_revoked`, `principal_disabled` |
| 5 | permission | `owner_required`, `agent_required`, `starter_required`, `recipient_refused` |
| 6 | not found | `unknown_principal`, `unknown_family`, `unknown_recipient`, `message_unavailable`, `unknown_grant`, `unknown_key`, `unknown_start_rule`, `unknown_start` |
| 7 | invalid input | A value the service refused (names, rules, limits such as `too_many_recipients`, settings, expiry, `invalid_mail_id`, `duplicate_mail_id`, `position_unknown`, `unsupported_start_kind`, `start_ended`) |
| 8 | protocol | `bad_request`, `frame_too_large`, `recipient_inbox_full`, `too_many_waiters`, `too_many_followers`, `too_many_connections`, `storage_full`, an answer that is not a response, or a `send --mail-id` that an older service answered without the Mail-Id |
| 9 | timed out | `wait` ended without mail |
| 10 | token input | The token file is missing, unreadable, not private, or empty, or no token was supplied |
| 11 | not installed | `wait --until-mail` found no store folder: commline is not installed here, or was removed |
| 12 | files differ | `agent check` found a file that differs, is missing or cannot be read. An outcome: the report is on standard output and standard error is empty |
| 13 | answers refused | `setup plan` refused the answers file, or `setup apply`, `setup link` or `setup undo` the plan file. Nothing was written |
| 14 | plan checks failed | `setup plan`: this machine did not pass a check; every failed one is listed |
| 15 | apply refused | `setup apply`, `setup link`, `setup undo` or `setup doctor --round-trip`: nothing was run or written; the message says why |
| 16 | apply incomplete | `setup apply`, `setup link` or `setup undo` stopped part of the way; run it again to go on |
| 17 | undo kept | `setup undo` is done and kept something it was to take back; the report on standard output names it, and nothing is on standard error |
| 18 | problems found | `setup doctor` found a problem; the report on standard output names it, and nothing is on standard error |

`install`, `uninstall`, `owner recover`, `mail-wake enable` and `mail-wake disable` use 0 (done), 1 (failed, with
the reason on standard error) and 2 (usage error), see [install.md](install.md#exit-statuses) for what the message says when launchd is involved.
`family migrate` uses the table above, see [cli.md](cli.md#family-migrate). `agent add` uses it too, see [cli.md](cli.md#exit-statuses-of-agent-add).

## commline-service

Started by launchd, not by a person. Details: [service.md](service.md).

| Status | Meaning |
|---|---|
| 0 | Stopped cleanly (SIGTERM or SIGINT) |
| 1 | Could not start |
| 2 | Usage error |
| 3 | Another service already runs on this store |

## agent-mail

The facade. Details: [interface.md](agent-mail/interface.md).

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

The switch kit. Its `3` is not the facade's `3`. Details: [kit.md](agent-mail/kit.md).
`mail-settings init`, `add-agent`, `apply` and `remove-agent` use it too: a master or an agent that is already as asked ends
with 0.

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
| 129, 130, 143 | A signal (SIGHUP, SIGINT, SIGTERM) ended a command a person runs: 128 plus its number. An event never ends this way |
