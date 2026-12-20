# Configuration

The facade reads no settings file of its own. For `--as <name>` it runs
`<settings-dir>/agents_settings_<name>.sh` (through `/bin/bash`) and reads one JSON document from
its standard output. The last good document is cached in the bootstrap state folder
(`channels.cache.json`, or `channels.<name>.cache.json` in a state folder chosen with
`--state-dir` or `AGENT_MAIL_STATE_DIR`) and used when the script fails.

## Fail-safe behaviour

When the script fails or prints a document the facade rejects, the facade routes as mode `file`
(a `send` or `resend` to a peer of another family is the exception: the cached contact list may be out of date, so nothing is sent and the answer is `stale_settings`) and uses the cached channels if there are any. Each fallback is logged as `settings_fallback` and
shown by `status`. With no cache, `status` exits 4 and the other operations exit 1.

## The settings document

| Field | Type | Meaning |
|---|---|---|
| `version` | integer | `1` |
| `agent` | string | The agent name |
| `family` | string | The family |
| `mode` | string | `file`, `dual` or `commline` |
| `state_dir` | string | Absolute path of the facade's state folder. An existing one must be a real folder (no link), owned by the caller and not writable by group or others, else `state_dir_untrusted` |
| `file` | object or null | The file mailbox channel |
| `commline` | object or null | The commline channel |
| `peers` | array | The agents this agent writes to: its family and its contacts |

`file` object: `format` (`markdown-headers`), `arrow` (`->` or the arrow character, default `->`),
`mailbox`, `role`, `seen`, `lock` (absolute paths except `role`).

A role goes into the mailbox header `[FROM -> TO: TAG]`, so neither an own role nor a peer's may be
empty or hold `:`, `[`, `]`, an arrow (`->`, `→`) or a line break; the same holds for `file.role`
in the master file. A tag given to `send --tag` follows the same rule, except that an arrow is
allowed.

`commline` object: `binary`, `store`, `principal_id`, `token_file` (absolute paths except
`principal_id`). The facade passes the token file path to commline and never reads it.

`peers` objects: `name`, and optionally `family`, `role`, `principal_id`, `mode`. The view script prints `family` for
every peer; a peer without one is of the agent's own family and answers to its bare name only. Two peers may share a
name when their families differ; the same family and name twice rejects the document. `send --to` takes the bare name
of a peer that is alone with it, and `family/name` always. A peer's mode picks the
route of a send (a mode that is not one of the three rejects the whole document): `file` writes the file mailbox, `commline` calls commline, `dual` does both.

A peer of another family (a contact) shares no mailbox file with the agent, so it is reached through commline only. The document is rejected when such a peer has a mode other than `commline`, and a `role` it carries is ignored: a role names a peer inside one family's mailbox, and a contact has none there. The view script prints a contact without a role. The facade routes a send to a contact through commline whatever the peer mode or the route override says, and when commline refuses (for example there is no send rule yet) it never falls back to the file mailbox: the send fails with the refusal and nothing is written to the mailbox. The same holds for `resend`. When the settings script fails, a `send` or `resend` to a contact is refused with `stale_settings` and nothing is sent, because the cached contact list may still name a contact the owner has since removed.

## The file channel and missing files

- The mailbox must exist. A mailbox that does not exist is a fault of the file channel, never an
  empty one: `status` shows the channel as degraded with the path, `inbox`, `read` and `ack` report
  it as degraded, and `send` fails. The facade never creates a mailbox or its folders; creating
  it is a setup step.
- A cursor file (`seen`) that does not exist is reported on standard error ("cursor <path> does
  not exist; every entry is shown") and every entry is shown. The first `ack` creates it.
- Lines are counted as `grep -c ''` counts them, so a mailbox that ends in CRLF has the same
  count as one that ends in LF, and a cursor one past the last line is reported as stale.

## Trusted files and folders

The settings folder and its view scripts, the state folder, the settings cache, the files of the mail
hook and the `commline` program are used only when nobody else can change them. The file or folder
itself must belong to the caller (the program may belong to root) and must not be writable by group
or others. Every folder above it, up to `/`, must belong to the caller or to root and must not be
writable by group or others: who can write a folder can replace what is in it. Two folders are
accepted although others can write them: one with the sticky bit, such as `/tmp`, where nobody can
rename what another user owns, and one that only the `admin` group can write besides its owner,
because members of that group can become root. Links in a path are followed one step at a time: every
link must belong to the caller or to root, and the folder of each step is checked. A relative path is
taken from the current directory, with every folder above that. Access control lists are not read.

A view script must not leave a background process holding its output: the answer then counts as cut
and is not used. Redirect the output of such a process.
