# Agents: setup, instructions, mail command and waiter

Status: settled as of the v0.2 release. The file names are working names.

```
commline agent add --store <folder> --family <f> --name <n> [--role <label>]
                   [--client claude-code] [--home <folder>] [--token-file <path>]
```

`agent add` needs the owner token (from `--token-file`, as for any owner command). It talks to the running
service and writes files; it prints the path of each file and never a token.

## What it creates

1. The principal, with the given family, role and name.
2. Its credential. The token is written to `<store>/agents/<id>.token` (mode 0600, created with `O_EXCL`;
   the folder `agents` is mode 0700).
3. The instruction file `<store>/agents/<id>.md` (mode 0600).
4. With `--client claude-code`, a mail command `<home>/.claude/commands/commline-<name>.md` (mode 0600),
   where `<name>` is the agent name in lower case with anything but letters and digits turned into a hyphen.
   The file is added to the install manifest, so `uninstall` removes it. `agent add` needs an install for
   this. It never overwrites a file that exists; it stops before creating anything.

If a file cannot be written after the principal was created, the principal is disabled and the error says so. The exit status is the class of the failure (see [the command page](cli.md#exit-statuses-of-agent-add)), not always 1: a service that is not running is 3, a refused token is 4 or 5, a name the service refuses is 7. With `--json` it prints one document, see [the JSON convention](json.md#agent-add).
`--name`, `--family` and `--role` must not contain control, format or line separator characters, backticks, `@` or `$`: a client may read `@` as a file to include and
`$` as a variable in the files written for the agent. The refusal names the character.

Neither text contains a token. They name the token file, and every command in them reads the token from it.

To set up a whole family at once and prove that their mail works, use
`commline family migrate` with a plan file instead of one `agent add` per agent. It creates the same files for
each agent and checks them. See [migration](migration.md) and [the command](cli.md#family-migrate).

## Checking the files: `agent check`

```
commline agent check --store <folder> --token-file <agent token file>
                     [--client claude-code] [--home <folder>] [--json]
```

`agent add` and `family migrate` write the instruction file and the mail command once and never refresh them,
so a file written by an older template, or edited by hand, goes unnoticed. `agent check` is the read-only look at
them. It compares each file with what the current templates produce for that agent and reports one state per
file. It never writes a file, never changes the manifest and never follows a link. The one thing it asks the
service is `whoami`, so no operation that changes anything is called.

- **Who the agent is** comes from the service: `whoami` with the token of `--token-file`, which must be the
  agent's own. The text of a file never decides the identity that fills the templates. The owner token and the
  observer token are refused with `agent_required` (exit 5). The token is read as every command reads it and is
  never printed.
- **Which files.** The instruction file is `<store>/agents/<principal id>.md`. The mail command is
  `<home>/.claude/commands/commline-<name>.md`, and only with `--client claude-code`; without it no command file
  is looked at and `command` is `null`. The templates are those of `agent add`, filled in with the installed
  `commline`, the store and the token file as `agent add` writes them.
- **States.**

| State | Meaning |
|---|---|
| `same` | The file holds exactly what the template produces |
| `differs` | The bytes differ; `first_difference_line` is the line of the first byte that does |
| `missing` | There is no such file |
| `unreadable` | It is not read: a symbolic link (not followed), something that is not a regular file, a file larger than 1048576 bytes, or a read error; `reason` says which |

- **Output.** Text, one state line and the path under it for each file, and for a difference its line:

```
instruction: differs
  <store>/agents/<id>.md
  first difference at line 3
command: same
  <home>/.claude/commands/commline-<name>.md
```

  A line of a file is never printed, so a token or any other content of a file cannot reach the output.
- **Exit status.** 0 when every checked file is `same`. 12 (`files_differ`) when one is `differs`, `missing` or
  `unreadable`: the report is on standard output and nothing is on standard error, because a difference is an
  outcome and not a failure, as the timeout of `wait` is (exit 9). A failure keeps its class: a service that is not
  running is 3, a refused token is 4 or 5, an unreadable token file is 10, a wrong command line is 2.

### The agent check document

With `--json` the report is one document, version 1 of [the JSON convention](json.md). A failure is the error
document of that page, and exit 12 prints this document on standard output.

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | `1` |
| `principal_id` | string | The id of the agent, from `whoami` |
| `family` | string | Its family |
| `role` | string or null | Its role, a free label; `null` without one |
| `name` | string | Its name |
| `ok` | boolean | `true` when every checked file is `same` |
| `instruction` | object | The instruction file |
| `instruction.path` | string | Where it is |
| `instruction.state` | string | `same`, `differs`, `missing` or `unreadable` |
| `instruction.first_difference_line` | integer or null | The line of the first difference; `null` unless `differs` |
| `instruction.reason` | string or null | Why it was not read; `null` unless `unreadable` |
| `command` | object or null | The mail command; `null` without `--client` |
| `command.path` | string | Where it is |
| `command.state` | string | As for the instruction file |
| `command.first_difference_line` | integer or null | As for the instruction file |
| `command.reason` | string or null | As for the instruction file |

## The instruction file

It says who the agent is (name, role, family, principal id), where its token file is, and lists the commands
with the installed `commline`, the store and the token file already filled in: `inbox`, `read`, `send`,
`acknowledge` and `wait --until-mail`. It states the rules:

- Reading a message never acknowledges it.
- Acknowledge a message after you have handled it, not before.
- Mail that is not acknowledged stays in the inbox.

## The mail command

For Claude Code, the file has a `description` header and four steps: list the inbox, read each message to
handle, handle it and then acknowledge it, and arm the waiter as a background command so that the session is
woken when mail arrives.

## The waiter

```
commline ... wait --until-mail
```

It has no time limit. It repeats `wait` cycles on its own and prints `mail` and exits 0 only when the caller
has pending mail. `--until-mail` cannot be combined with `--timeout`. It does not acknowledge anything.

| Situation | Behaviour |
|---|---|
| The `wait` cycle times out | starts the next cycle |
| The service is not reachable (a restart) | prints a note to standard error, pauses one second and tries again |
| The answer is not a valid response | pauses one second and tries again, without a note |
| The token is refused (unknown, revoked, principal disabled) | exits 4 |
| Any other failure the service names | exits with the status of its class (see [the command](cli.md)) |
| The store folder does not exist (commline is not installed here, or was removed) | exits 11 |
| Any other error of `commline` itself | exits 1 |
| The token file cannot be read | exits 10 |

Because it retries while the service is down and the store folder exists, a waiter outlives a service restart
or an upgrade. A service that is stopped for good while the store folder stays keeps the waiter retrying.
