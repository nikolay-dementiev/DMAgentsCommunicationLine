# Setup: what is already here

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
| `commline` | `state`: `running`, `stopped`, `absent` or `unknown`; `binary`, `store`, `owner_token_present` |
| `mail_kit` | `state`: `present`, `absent` or `unknown`; `master`: `readable`, `absent`, `invalid`, `unknown_version` or `unknown`; `agents`: `name`, `family`, `mode`, `mailbox` |
| `clients` | per client: `id`, `state` (`found`, `not_found`, `unknown`) and `files` |
| `shared_files` | the `AGENTS.md` files of the named folders, which several clients read |
| a file | `path`, `scope` (`user`, `project`), `bytes`, `has_mail_block`, `in_git_repository` |
| `mailboxes` | `path`, `format` (`supported`, `supported_with_unparsed`, `unsupported`), `reason`, `addresses`, `entries`, `agents` |
| `channel` | `recommended`: `commline`, `file`, `keep` or `unknown`; `reason` |
| `unknown` | `path` and `why` |
| `truncated` | `true` when the walk stopped at its limit |

`channel` is what a new agent should get: `file` where commline cannot run, `keep` where agents are
already set up, `unknown` where something could not be read, and `commline` otherwise.
