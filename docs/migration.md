# Moving an agent family to commline

Status: settled as of the v0.2 release.

A family is a group of agents that work together. This page is the checklist for moving one family from
another way of passing messages (files, a shared folder, a chat) to commline. `commline family migrate` does the
mechanical part: it creates the principals, their token files, their instruction files and their mail commands,
and proves that mail flows. Everything around it is yours: when to start, when to stop the old channel, and how to
go back.

Move one family at a time. A family that has not moved keeps working as before; commline does not touch it.

## Before

1. Install commline and check that the service answers. See [install](install.md).
   `commline health --token-file <owner token file> --store <store folder>` prints the report.
2. Write the plan file: one family and its agents, one or more. The family, the names and the roles must not contain
   control characters, backticks, `@` or `$`, and two names must not give the same mail command file name (the name in lower
   case with anything but letters and digits turned into a hyphen). The family and the names must not start or end
   with whitespace.

   ```json
   {"family": "example", "agents": [
     {"role": "planner", "name": "example-planner", "client": "claude-code", "reads_family": true},
     {"role": "builder", "name": "example-builder", "client": "claude-code"},
     {"name": "example-reviewer"}]}
   ```

   `role` is an optional label and gives no right. An agent that has to read the mail its family sends gets
   `"reads_family": true`, which creates a read grant on the family. A plan written for 0.1, with a `head`, needs
   that field on the head (see [the command](cli.md#family-migrate)).

   `client` is optional. With `claude-code` the agent gets a mail command under `<home>/.claude/commands`; without
   it, no command file is written. A field that is not in the format is refused, so a typo is not ignored.
3. Decide how the family will talk across families. Messages inside a family are allowed. Mail between two families
   needs a rule (`commline rule add <from> <to>`), which `family migrate` does not create. See [access](access.md).
4. Run the check without creating anything:

   ```
   commline family migrate --store <store folder> --plan <plan file> --token-file <owner token file> --dry-run
   ```

   Without `--token-file` the owner token is read from standard input. The command prints what it would create and
   exits 0, or it lists every fault it found and exits 1. It checks the install, the service, the owner token, that
   no enabled principal of that family already has one of these names, and that no file is in the way at the mail
   command of any agent of the plan, also of an agent without a client. Keep the output: it is the list of what the
   run will create.

Creating the principals changes nobody's mail. The old mailbox of the family does not have to be quiet yet; that
matters at cutover.

## Run

```
commline family migrate --store <store folder> --plan <plan file> --token-file <owner token file>
```

Add `--json` for the report as one JSON object (see [the command](cli.md#family-migrate)). The command:

1. checks everything the dry run checks, and stops without creating anything when a check fails;
2. creates the agents in the order of the plan file, each with its read grant when the plan asks for one. If one
   cannot be made, it revokes the grants and disables the principals this run already made, and says so (when the grants
   cannot be listed, it names the principals that may still have one);
3. proves the mail with the new token files in a ring: every agent sends to the next one in the plan and the last
   to the first (a single agent to itself), and every recipient reads and acknowledges. Then it lists the family
   and checks that it is exactly the planned agents, all enabled, with nothing pending, and checks that every file
   it wrote is private and holds no token where none belongs.

Exit status 0 means the proof held. The report lists, for every agent, the principal id, the token file, the
instruction file and the mail command file. Keep it: it is the list of what to hand to each session.

### When the plan is wrong

A plan problem exits 2 and names the file and the field, for example `plan.json: agents[1].name: must not be
empty`. Nothing was created. Fix the file and run again.

### When a check fails

Exit 1, nothing created. The message lists every failure, not only the first, so one run shows the whole list.
A file at the mail command of any agent of the plan counts, also for an agent without a client, because it would be
taken for that agent's mail command. A file that is in the way is never overwritten; move it aside or give the agent
another name.

### When an agent cannot be created

Exit 1. The principals this run had already made are disabled, and the message names them with their files. Their
token, instruction and mail command files stay where they are. Before you run again, move the mail command files
named in the message aside: a command file that exists blocks the next run. The disabled principals do not block
it and are left alone by it.

### When the proof fails

Exit 1 with the name of the step that failed. The principals **were created and are still enabled**; the message
lists each with its id and files. The run does not undo them, because the cause may be in the environment and the
agents themselves may be fine.

A second run with the same names is refused while those principals are enabled, so after a failed proof:

1. Read the failed step and its reason. Check the same thing by hand with the new token files: `inbox`, `send`,
   `read` and `acknowledge` with the token file of one of the agents.
2. Fix the cause. If the principals are good, use them as they are: the files named in the message are complete.
3. If you want to run again, disable the principals first (`commline principal disable <id>`, one per id in the
   message) and move aside the mail command files named in the message. A disabled principal does not block the
   next run; the new run creates new principals with new ids and new token files. The old token files and
   instruction files stay in the store folder and are harmless.

### When a run is interrupted

SIGINT (Ctrl-C), SIGTERM and SIGHUP (a closed terminal) do not cut a run short in the middle of a request. The run
waits for the answer of the request it has sent, then stops before the next one:

- **while it creates the agents** (up to and including the last request of the creation): it revokes the grants it
  gave, then disables the principals it made, and exits 1. The error says `interrupted by <signal>` and names what
  was undone, the grant ids included. When every step of the undoing works, nothing is left enabled and the same
  plan can be run again after the mail command files named in the error are moved aside; a step that fails, as with
  a service that has stopped, is named as still enabled or still there;
- **during the proof**: as after a failed proof step, the principals stay enabled and their grants live. The error
  names the step and every grant id. Follow [when the proof fails](#when-the-proof-fails). A signal that arrives
  after the last request of the proof has nothing left to stop: the run finishes and reports success;
- **during a dry run**: nothing was created and the signal ends the command as usual.

A second signal does not stop the undoing. A signal that was already ignored when the command started, as `nohup`
leaves SIGHUP, stops nothing. A request is waited for however long the service takes, and so is the lock of the
install manifest: a run that waits for one of them that never comes ends only by a signal that is not handled here,
such as SIGQUIT or SIGKILL, with the leftovers described below.

SIGKILL and a power cut cannot be handled, and SIGQUIT is not: nothing is undone. The principals the run had made stay enabled, their
files stay, and so do their read grants. A second run is then refused because an enabled principal with one of the
names exists. To clean up:

1. `commline grant list`, and `commline grant revoke <id>` for every live grant whose reader is one of the
   left-over principals (`commline principal list` shows their ids).
2. `commline principal disable <id>` for each of them.
3. Move aside their mail command files, and run again.

Disabling a principal does not revoke its grants: a later `principal enable` would give it the family's mail back.

## Parallel run (optional)

A family may keep its old transport next to commline for a while. Which of them carries the mail of each agent is
decided outside commline, agent by agent, by whatever tooling the owner uses; commline does not route between the
two and does not need to know about the other. The old transport is retired only when nothing addressed in it is
unhandled and nobody writes to it any more. Until then, do not send the same message on both.

## Cutover

1. **Check that the old mailbox of the family is quiet.** Nobody writes to it any more.
2. **Count its entries.**
3. **Check that every reader is at the last entry and that no entry is unhandled.** Handle what is left first.
4. **Record the counts** (entries, and where each reader stands), so that you can show later that nothing was lost.
5. **Write a last entry saying that the old mailbox is retired** and that mail goes over commline from now on.
6. Only then switch the sessions: give each its instruction file and, for a client, its mail command (the
   instruction file has the commands with the store and the token file already filled in), and arm each session's
   waiter (`commline ... wait --until-mail`, see [agents](agents.md)).
7. Send one real message to each agent and check that it was read and acknowledged.

Switching before step 3 loses the entries nobody handled, the same way disabling before the drain loses mail at
rollback.

## Run period

- `commline health --family <name>` shows pending mail, overdue mail and who is not listening with mail waiting.
  See [health](health.md).
- `commline principal list --family <name>` shows who is enabled and who is listening.
- A message that nobody acknowledges stays pending. Look at `overdue` before you decide that something is lost.
- From the cutover on, the family's next task runs over commline only. Check `commline health --family <name>` at
  each gate.

## Rollback

Go back in this order; the order is what keeps mail from being lost.

1. **Drain.** Stop sending new mail on commline, then let the agents read and acknowledge what is waiting.
   Re-open the old channel for new messages.
2. **Check that nothing is pending.** `commline health --family <name>` must show no pending mail for the family
   and `principal list --family <name>` must show `pending 0` for every principal. If something is pending, read
   it and handle it on the old channel, then acknowledge it.
3. **Disable last.** `commline principal disable <id>` for each principal of the family. A disabled principal
   cannot use its token; its mail stays in the store. `commline principal enable <id>` brings it back.

Disabling before the drain makes the pending mail unreachable for its recipients until you enable them again.
Nothing is deleted by a rollback; to remove the files commline wrote, see `uninstall` in [install](install.md).
Never delete the old mailbox file: it is the archive.
