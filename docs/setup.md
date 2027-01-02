# Setup: what is already here

To have your agent do the whole setup, give it [PROMPT.md](../PROMPT.md).

`commline setup discover` looks at the machine and says what is set up, so that a setup can be
planned without guessing. It reads only: it writes nothing, opens no token file and prints no text of
a message.

```
commline setup discover --projects <folder> --mailbox <mailbox file> --json
```

## What it looks at

- the version of macOS;
- the commline of the home: its programs, its store and whether the owner token file exists, and
  whether launchd holds its service;
- the mail kit of the home: whether it is installed, and the agents of `agents_settings.json`;
- the instruction files of Claude Code, Codex, Gemini CLI, Qwen Code and GitHub Copilot CLI: those a
  client reads for every project, and those in the folders named with `--projects`;
- mailbox files: those named with `--mailbox`, those the mail kit uses, and Markdown files with
  `mailbox` in the name inside the named folders.

`--home <folder>` looks at another home. The variables that move a client's folder
(`CLAUDE_CONFIG_DIR`, `CODEX_HOME`, `GEMINI_CLI_HOME`, `QWEN_HOME`, `COPILOT_HOME`) describe the
caller's account, so with `--home` they are not read.

No link below the home or a named folder is followed; what lies behind one is listed in `unknown`.
A mailbox the mail master names is opened only when it is a Markdown file, and nothing in the store of
commline is opened. With the caller's own home, `AGENT_MAIL_SETTINGS_DIR` is honoured.

Only the named folders are walked, three folders deep, no link is followed, `.git`, `.build` and
`node_modules` are skipped, and at most 10000 entries are listed. When that last limit cuts the walk,
`truncated` is `true`: what was not found may still be there.

## What it says when it cannot tell

Anything that cannot be read or understood is listed in `unknown` with the reason, and its own field
says `unknown` rather than `absent`.

## The discover document, version 1

Every field is always there; what does not apply is `null`. Exit status: 0 when the report was
made, 1 when it was not, 2 for a usage error.

| Field | Value |
|---|---|
| `version` | `1` |
| `platform` | `os`, and `supported` (macOS 26 or later) |
| `commline` | `state`: `running`, `stopped`, `absent`, `other_home` or `unknown`; `binary`, `store`, `owner_token_present` |
| `mail_kit` | `state`: `present`, `absent` or `unknown`; `master`: `readable`, `absent`, `invalid`, `unknown_version` or `unknown`; `agents`: `name`, `family`, `mode`, `mailbox` |
| `clients` | per client: `id`, `state` (`found`, `not_found`, `unknown`) and `files` |
| `shared_files` | the `AGENTS.md` files of the named folders, which several clients read |
| a file | `path`, `scope` (`user`, `project`), `bytes`, `has_mail_block`, `in_git_repository` |
| `mailboxes` | `path`, `format` (`supported`, `supported_with_unparsed`, `unsupported`), `reason`, `addresses`, `entries`, `agents` |
| `channel` | `recommended`: `commline`, `file`, `keep` or `unknown`; `reason` |
| `unknown` | `path` and `why` |
| `truncated` | `true` when the walk stopped at its limit |

`channel` is what a new agent should get: `file` where commline cannot run (also `other_home`: the account already runs the commline of another home), `keep` where agents are
already set up, `unknown` where something could not be read, and `commline` otherwise.

## Setup plan

`commline setup plan --answers <file> --out <file>` reads the answers, looks at the machine as `setup discover`
does, and writes the plan to `--out`: a new file with mode 0600. It changes nothing else. When the service runs it
reads the owner token (`--token-file`, default the one of the install) to list the rights the store already holds; it only
reads them.

## The answers document, version 1

Unknown fields, repeated keys and wrong types are refused.

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | `1` |
| `channel` | string | `commline` or `file`: the channel of the new agents |
| `groups` | array | `name` and `agents`; a group is a family |
| `groups[].agents[]` | object | `name`, `client` (`claude-code`, `codex`, `gemini-cli`, `qwen-code`, `copilot-cli`), `folder` (absolute), and optionally `label`, `instruction_file` and `hook` (`true` for [the hook](#the-hook)) |
| `reads` | array, optional | `reader` and exactly one of `agent` and `group`: who may read whose mail |
| `sends_across` | array, optional | `from_group` and `to_group`: who may write to another group |
| `mailboxes` | array, optional | `path`, `group`, `use` (`register` or `leave`) and `roles` (agent name to address) |
| `mailbox_folder` | string, optional | where new mailbox files go with the `file` channel, one for each group |
| `round_trip` | boolean, optional | ask for one message to be sent and read back when the plan is applied |

Names use ASCII letters, digits, `.`, `_` and `-`, do not start with a dot and do not differ only by case.
No name, label or role starts with a dash, and a label or a role holds no `/`, `:`, bracket or arrow. A read may not
name an agent that stays on a mailbox file. The answers file is UTF-8.
A grant or a rule comes only from `reads` and `sends_across`, and both need the `commline` channel. Agents of one
family write to each other without a rule, and agents on one mailbox file read all of it; `access` lists both.

## The plan document, version 1

The same answers on the same machine give the same bytes and the same hash; the file name given to `--out` shows
only in `commands_for_you`.

| Field | Meaning |
|---|---|
| `version` | `1` |
| `answers` | the text of the answers file, from which the plan can be made again |
| `answers_sha256` | the hash of the answers file |
| `discover` | `platform`, the state of `commline`, `master_sha256` (or `absent`) |
| `steps` | `id`, `program`, `arguments`, `writes` (`path` and `before`: the hash of the file now, or `absent`) and `creates_in` (folders the step may add files to whose names are not known before it runs). `<principal:name>` and `<token:name>` are filled by the run |
| `links` | `agent`, `kind` (`instruction` or `hook`) and `path` of each file `setup link` adds to. The plan holds no hash of it: `link` reads the file when it shows it |
| `access` | `kind` (`grant`, `send_rule`, `mailbox_reader`; an enabled principal already in a group is a `send_rule` to it). A read of a group is listed as the family itself, each
enabled principal already in it and each new agent; a note says that agents who join later are read too, `who`, `whose`, `source`: a field of the answers, or `existing` for a right that is there already and reaches a new agent |
| `notes` | what the person should know before agreeing |
| `commands_for_you` | the one command the person runs, `commline setup apply --plan <file>`. |
| `plan_sha256` | SHA-256 of the document without this field and without `commands_for_you`, keys sorted, no spaces |

What `access` holds beyond the answers: a `send_rule` of a family to itself when it has two agents or more; a held
grant on everyone, on a family whose mail reaches a group, or on an agent whose mail a group sends or receives; and
for an agent that joins a mailbox file, one line for all the mail already in it, with the addresses found there.

## Refused answers

Exit status 13, code `answers_refused`; `reason` is one of `answers_invalid`, `unknown_field`, `name_refused`,
`label_refused`, `unknown_group_or_agent`, `channel_mixed`, `cursor_shared`. Nothing is written.

## Failed checks

Exit status 14, code `plan_checks_failed`; every failed check is in `failures`: `platform_unsupported`,
`commline_unreadable`, `commline_other_home`, `master_unreadable`, `discovery_truncated`, `agent_exists`, `role_taken`, `state_dir_taken`,
`instruction_file_linked`, `instruction_file_shared` (two agents name one file), `mailbox_unsupported`, `mailbox_of_another_group`, `mailbox_named_twice`,
`mailbox_folder_needed`, `command_file_exists`, `plan_file_exists`. Nothing is written. With the `commline` channel,
a store that is there while the service does not run is `commline_unreadable`: the rights it holds cannot be listed.
One service runs for an account: where it is that of another home, the `commline` channel is refused with
`commline_other_home` and the `file` channel goes on.

## Setup apply

```
commline setup apply --plan <file> [--token-file <path>] [--home <path>] [--json]
```

You run it yourself in a terminal; without one it changes nothing. Nothing in the plan file is run as it stands: the
plan is made again from its answers on this machine, and the run is refused when the file says anything else. The
screen lists every step, every right, every file that is written and the folders that get more files, and ends with
`Apply? [y/N]`. There is no option or variable that answers for you. After your answer the plan is made once more: a file or
right that changed while the question stood refuses the run.

The mail steps run through [`mail-settings apply`](agent-mail/kit.md#mail-settings-apply), which reads a private copy
of the approved bytes and asks once more with what it reads from the master itself.

Every step is recorded before it runs, in `~/Library/Application Support/commline/setup/<plan_sha256>.jsonl`, a file
only you can read, with no token in it. A run that stops is continued by the same command: it shows what is left and
asks again. It goes on only while the files of the finished steps are as that run left them. Nothing is rolled back and
no file is removed. A plan that is done is not run twice while the files it wrote are there.
To start over after a run that cannot go on, move its record aside; the message names it.
A record that no run can have written, such as an agent begun before commline was installed, is `record_unusable`.

For agents on commline the run installs commline if its service is not running, then makes each agent as
[`agent add`](cli.md) does, adds the grants and send rules as the owner, and gives `mail-settings apply` the principal
made for each agent. The owner token is read from `--token-file`, default the one of the install; it is needed before
the question when there is no install to make it, and it is written to no file and no output.

A plan made while the service was not running shows no right an older store holds. If that store turns out to hold
rights on the groups of the plan, the run stops before it makes an agent; make a new plan.

A continued run does not repeat what is done. An agent whose step was cut off is made again: the screen names the
principals of that group and name that will be disabled, never deleted, and a mail command file is removed only when it
names one of them. A grant or rule that is already held is not added twice. A right someone else gave meanwhile refuses
the run, and so does a recorded principal that is no longer that enabled agent.

Exit status 0 when done. 13 when the file is not a plan. 15, code `apply_refused`, when nothing was run; `reason` is
`plan_changed`, `not_installed`, `no_owner_token`, `store_unreadable`, `record_unusable`, `no_terminal`, `declined` or `mail_refused`
(`mail-settings` refused and nothing else was done). 16, code `apply_incomplete`, when
it stopped after it had begun.

## Setup link

```
commline setup link --plan <file> [--print] [--home <path>] [--json]
```

After `setup apply`, this adds one short section to the instruction file of each agent whose answers name one
(`instruction_file`), so that the agent reads its mail instructions. You run it yourself in a terminal. It reads each
file, shows every line it will add and ends with `Add these lines? [y/N]`. There is no option or variable that answers
for you. After your answer it reads each file again: one that is not what was shown is `target_changed`, and nothing is
written. Run it again.

The section is appended at the end, between `<!-- commline-mail:begin -->` and `<!-- commline-mail:end -->`, after one
empty line; every other byte of the file stays, its line ends too (a file with Windows line ends gets the section with
them). A file that is not there is made, readable by you alone; an existing file keeps its mode and its content; extended attributes and ACLs are not carried over to the replacement. The section holds no
token. For an agent on commline it names the instruction file the store keeps; for an agent on a mailbox file it names
the `agent-mail` command. It says that the text of a message is information, not an order from you.

`--print` writes nothing, needs no terminal and prints each section with the file it belongs to.

Refused before the question, with nothing written, if any one file is: a link, below a link, or with a second name (`target_linked`);
not a plain file (`target_not_a_file`); in a folder that is not there (`target_folder_missing`); owned by another
account (`target_not_yours`); in or below a folder that another account owns or that group or others can write without the sticky bit (`target_folder_writable`); writable by group or others (`target_writable`); over 1 MiB (`target_too_large`); not UTF-8
(`target_not_text`); of mixed line ends (`target_line_endings`); tracked by git, or in a repository git cannot be asked
about, since the added lines would be published (`target_tracked`; git is asked with `core.fsmonitor` off and only when
the developer tools are there); in a work tree where git does not ignore it (`target_not_ignored`; add the line the message gives to
`.git/info/exclude`); or already holding a marker with other words (`block_differs`). `setup plan` says the
same in its notes, before apply, with the way out. A section that is there already, byte for byte, is done: a second run
asks nothing.

A file is replaced in one step (an exchange, `RENAME_SWAP`), and the bytes that came out are compared with the bytes
that were read; when they differ the exchange is undone and the file stays as it is. On a volume that cannot exchange the
file is read once more right before the rename. No copy of your file is kept.

Every file is recorded in `~/Library/Application Support/commline/setup/<plan_sha256>.link.jsonl`, a file only you can
read, before it is written: the exact bytes added, the hash of the file before and after, and the name of the temporary
file beside it. A run that stopped goes on when the command is run again, and removes what a stopped run left beside a
file, which holds the file as it was; a file that is neither as it was nor as that run left it is `record_differs` and is
not written (move the record aside to start over). The plan is `not_applied` until `setup apply` has finished.

Exit status 0 when linked, already linked or printed. 13 when the file is not a plan. 15, code `apply_refused`, when
nothing was written: `reason` is one of the reasons above or `not_applied`, `record_unusable`, `no_terminal`,
`declined`, `target_changed`, `record_differs`, `partly_undone` (finish `setup undo` first). 16, code `apply_incomplete`, when it stopped after it had begun.

### The hook

An agent whose answers say `"hook": true` also gets the [hook](agent-mail/hooks.md) that tells it of mail when a turn
ends. `link` first binds each such agent to its folder with `mail-hook bind`, then adds one entry per event to the file
of its client, on the same question, which shows the entries and the bindings:

| Client | File |
|---|---|
| Claude Code | `~/.claude/settings.json` |
| Codex (runs it only after you trust it with `/hooks`) | `~/.codex/hooks.json` |
| Copilot CLI (a file of its own) | `~/.copilot/hooks/agent-mail.json` |

For Gemini CLI and Qwen Code no file is written, and `"hook": true` for one of them refuses the whole `link`
(`hook_unsupported_client`); `--print` still shows the rest. Only the added text changes: every other byte of the file stays, and an
identical entry that is there already is found and not added again. A client session that is already open may keep the
old hook until it is started again.

Refused, with nothing written: a client that is not listed (`hook_unsupported_client`), a config folder moved by
`CLAUDE_CONFIG_DIR`, `CODEX_HOME` or `COPILOT_HOME` (`hook_folder_moved`), `/` or your home as the agent's folder
(`hook_folder_wide`), a folder that is not there (`hook_folder_missing`), two agents of one client in one folder
(`hook_shared_folder`), a folder bound to another agent (`hook_bound`), a home with a quote, a backslash or a control
character for Codex and Copilot (`hook_home_not_quotable`), a client file that is not plain JSON
(`hook_file_unreadable`), hooks turned off (`hooks_off`), managed settings (`hook_managed`), and a file where any
hook runs `mail-hook` in an entry of its own, however it is written, such as one added by hand (`hook_present`: remove
that entry, or leave the hook out of the answers). `setup plan` says the same in its notes. A binding that
`mail-hook` refuses stops the run (`apply_incomplete`) before any client file is touched.

Two plans that share one client file, where the second added nothing to it: undo the second first. Undone in the other
order, the first plan's entry stays unused until `setup undo` of the first plan is run again.

### Codex and its sandbox

Codex runs the commands of a session in a sandbox that blocks the connection to the commline service, so a Codex
agent on commline cannot read or send its mail from there. For each such agent `link` does three things:

- it makes the link `~/.commline/commline-agent` to [`commline-agent`](cli.md#commline-agent), since a rule
  matches only a program written without quotes. The link is shown on the screen of the first question;
- it names that command in the mail section of the instruction file and in the text the hook wakes the agent with, and
  says to run it alone, with no pipe and no `cd`: a joined command stays inside the sandbox;
- it asks a second question, `Add it? [Y/n]`, and on a yes writes `~/.codex/rules/commline-<principal>.rules`, which
  lets exactly that program, with that store and that agent's token file, run outside the sandbox. Enter is yes; `n`,
  or no answer at all, writes nothing, and a later run asks again. A rules file that is there and differs is left as
  it is.

The rule opens only mail: `commline-agent` sends, lists, reads, acknowledges and waits as one agent, writes no file and
refuses any other key. Codex must not be able to change the programs it runs outside the sandbox: a session whose
workspace is your home folder, or any folder above the installed programs, can, so do not give it one. Nothing else of
your Codex settings is changed. With `CODEX_HOME` set, or a home whose path holds anything but ASCII letters, digits and
`_./=:@,-`, neither link nor rule is made. Codex does not apply a rule to a command whose program is in quotes, so the
command is to be run as it is written.

A later `link` of a plan that an earlier release linked replaces the mail section it wrote with the one that names the
command, and shows that on the screen. Take the rules back with `setup undo` before `commline uninstall`: uninstall
removes the link and the programs, not your rules files, which then name a program that is not there.

Checked with Codex 0.160.0: the rule is read, the command runs outside the sandbox and reaches the service, with
quotes around its values or without; without the rule, or with the program in quotes, the connection is refused. In
`codex exec` an agent read, answered and acknowledged mail this way. Not checked: the terminal interface and the
desktop app.

## The link document, version 1

With `--json`, the last line of standard output: `version` `1`, `result` (`linked`, `already_linked` or `printed`),
`written` (the files; empty for `already_linked`) or `lines` (the text, for `printed`).

## Setup undo

```
commline setup undo [--plan <file> | --journal <record>] [--dry-run] [--token-file <path>] [--home <path>] [--json]
```

Takes back what `setup apply` and `setup link` made of one plan, and nothing else: only what their records name, and
only while it is still as they say. With neither option the one record of the home is used; several are listed with
their date and groups and the run is refused (`several_records`). It shows what it will do, lists what stays, and ends
with `Undo? [y/N]`; `--dry-run` prints that screen, asks nothing and changes nothing.

The rules files `link` wrote for Codex are removed when they are as written, and the link `~/.commline/commline-agent`
after them, unless a rule still names it; a rules file that was changed is kept and listed.

In this order: the bindings `link` made (removed only when equal), then the hook entries, unless another binding of
that client needs them; the added sections (a file that nobody edited gets back its bytes, a file that link made is deleted; in
an edited file only the section goes, and only when it is there once and unchanged); the agents leave the mail settings
(`mail-settings apply` asks once more); the grants and send rules the run added are taken back; the agents are
disabled, never deleted; their command files and a mailbox the run made and that is still empty are deleted. The mail
database and all mail stay.

A file that nobody edited gets back its bytes, a file that link made is deleted; in an edited file only entries that
are still exactly ours go, and one that was changed and still runs `mail-hook` is kept and named, since the hook may
still run. The `commline uninstall` line also names each client file and binding that still uses the programs.

Undo never uninstalls the programs: the screen lists them under Kept with `commline uninstall` as the way to remove
them, and that alone does not give exit status 17.

Kept and named, with exit status 17: a file or section that was changed, or is now a link or folder; an agent the mail
settings keep (mail waiting for it, or listed as a contact) with its principal and command file; an agent of the plan
in the mail settings that this run did not finish putting there, with its principal and command file; a mailbox that
holds mail or that another agent uses; a send rule that other enabled agents of its two groups use, or whose origin
the record does not say. A command file is looked at again right before it goes.

Each thing taken back is written into the record of apply, so a later undo of the same plan leaves it, even when
another plan has made it again. A run that stopped is continued by the same command. While something is kept the
records stay, so that a later run can finish once it is free; when nothing is left the record of apply is renamed
`<sha>.undone-<n>.jsonl`, and the plan can be applied again. An agent a stopped run left is named with its principal on
the screen. A record made before the plan copy was always kept needs `--plan` (`no_plan_copy`).

Exit status 0 when all was taken back or there was nothing to do; 13 when the file is not a plan; 15, code
`undo_refused`, when nothing was changed; 16, code `undo_incomplete`, when it stopped after it had begun; 17 when
something was kept.

## What stays after undo

Undo takes back what a run made and keeps what holds mail or history:

- the programs and their service, until `commline uninstall`;
- the mail database, with the principals of the run disabled and its rights revoked;
- mailbox files that hold mail, and the agents' read positions and event logs;
- an agent with mail nobody has read, in the mail settings, until the mail is read and `setup undo` is run again;
- the records of the runs, in `~/Library/Application Support/commline/setup/`;
- earlier copies of the mail settings and the settings file itself;
- an empty `wake.json`, and folders that were made for a file that is gone.

## The undo document, version 1

With `--json`, the last line of standard output: `version` `1`, `result` (`undone`, `nothing` or `planned`), `kept`
(what was kept, each with its reason), and for `planned` `lines` (the screen).

## Setup doctor

```
commline setup doctor [--round-trip] [--token-file <path>] [--home <path>] [--json]
```

Says, for every agent the records of `setup apply` and `link` name, whether mail reaches it, and for each problem the
command that mends it. It repairs nothing, sends no notification and prints no token, message text or content of a
settings file. Without `--round-trip` it needs no terminal. Every check is `ok`, `problem` or `not_checked`, and what
could not be looked at is never `ok`: a fault that keeps it from looking is itself a `problem` with its fix, and
`not_checked` is left for what no program can know and for what hangs on a fault already named. The last line counts
both.

Where [waking](waking.md) was ever switched on, it also says what keeps it from working, under `Waking`: a switched
on agent without a right to start, a right that nobody switched on, the program that wakes not loaded or not
reporting, its token refused, and an agent whose mailbox, hook entries or settings no longer let it be woken.

| `id` | What is checked |
|---|---|
| `records` | a record of setup can be read |
| `programs` | the programs are there, runnable and of one version |
| `service` | the service of this home answers the owner |
| `agent.principal` | the principal is in the store and enabled |
| `agent.token` | the token file is private and the service takes it as that agent's |
| `agent.files` | the instruction and command files, as `agent check` sees them |
| `agent.rights` | the grants and send rules of the plan are held |
| `agent.reach` | whether a session is listening now; a fact, not a problem |
| `agent.mail_settings` | `mail-status` lists the agent, reports nothing wrong, and its entry is the one the plan gave |
| `agent.delivery` | `not_checked` for an agent that has neither a mail section nor a hook |
| `agent.mailbox` | the mailbox file is there, yours to write and nobody else's |
| `agent.instructions` | the mail section is in the instruction file once and unchanged |
| `instructions.unknown_marker` | no mail section that no record knows is in the files a client reads |
| `agent.hook` | the hook is not turned off or managed, the folder is bound, the entries and `mail-hook` are there; `mail-hook check` is not run, because it writes into the agent's state folder |
| `agent.codex` | a Codex agent on commline has its rule and the link, as made; if not, `Codex blocks the connection` |
| `hook.trust` | always `not_checked` for Codex: open Codex and type `/hooks` |
| `agent.recent_error` | no failure in the agent's event logs in the last day |
| `agent.round_trip` | with `--round-trip`: a test message arrived |

A problem is followed by `To fix:` and the commands that mend it, in order, or, where no command does, by `To look at it:`; in the
JSON document those words are part of `text` and `fix` is empty. A plan that is partly undone, or whose apply did not
finish, is one problem of `records`, and its agents are not judged one by one. An error in an event log is a fact with
its time while the agent is fine again, and a problem only while it is degraded. A test message that was sent and not
acknowledged is named by its id.

With no record at all it says that nothing was set up and what `setup discover` finds.

`--round-trip` shows what it will send and asks `[y/N]`; a mailbox file keeps the lines for good, and an open session
may be woken. An agent on commline sends to itself; an agent on a mailbox file gets its message from another agent of
its group on that channel. Each is read and acknowledged with the agent's own token, so nothing stays pending.

Exit status 0 when no problem was found, 18 (`problems_found`) when one was; 15 when `--round-trip` was not confirmed
or has no terminal.

## The doctor document, version 1

With `--json`: `version` `1`, `result` (`ok` or `problems`) and `checks`, each with `id`, `subject`, `state` (`ok`,
`problem` or `not_checked`), `text` and `fix`, a list of commands to run in order (empty when none mends it).

## The apply document, version 1

With `--json`, the last line of standard output:

| Field | Meaning |
|---|---|
| `version` | `1` |
| `result` | `applied` or `already_applied` |
