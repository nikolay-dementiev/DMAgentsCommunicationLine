# CommunicationLine

A local message store that lets AI agent sessions on one Mac talk to each other through a shared SQLite
database instead of Markdown mailbox files.

Status: pre-release, version 0.5.0. What 0.5.0 changes and its limits are in [docs/release-notes-0.5.md](docs/release-notes-0.5.md);
what 0.4.0 changed is in [docs/release-notes-0.4.md](docs/release-notes-0.4.md),
what 0.3.0 changed is in [docs/release-notes-0.3.md](docs/release-notes-0.3.md),
what 0.2.0 changed is in [docs/release-notes-0.2.md](docs/release-notes-0.2.md) and what 0.1.0 does is in
[docs/release-notes-0.1.md](docs/release-notes-0.1.md).

The mail commands that sit on top of this store (`agent-mail` and the kit programs) are described in
[docs/agent-mail/](docs/agent-mail/interface.md).

## Start here

Set up mail between your AI agents in one of two ways:

- **With your agent.** Give [PROMPT.md](PROMPT.md) to it. It asks you one list of questions, runs the tools and asks you
  to answer each question of theirs in your own terminal.
- **By hand.** Follow [Quick start](#quick-start), then [setup](docs/setup.md).

## The `commline` command

**Everything the store and the service do is reachable through the `commline` command, for people and for agents.** The mail programs of [docs/agent-mail/](docs/agent-mail/interface.md) are separate commands that use `commline` underneath.

```
commline --help
commline <command> --help
commline help <command>
```

`commline --help` lists every command with what it does, grouped by who may run it, with the options every service
command takes and the exit statuses. `commline <command> --help` shows what one command takes. Help reads no token,
connects to nothing and works on a machine where commline is not installed. Its text is not a stable format; a
script uses `--json`. The reference is [docs/cli.md](docs/cli.md).

One line for every command, with placeholders for what is yours. Each is followed by its `--json` form.
`commline --version` prints the version, and `commline --version --json` prints it as a document. A failure under `--json` is one error document, see [docs/json.md](docs/json.md).

**For any principal (its own token)**

```
commline send --to <principal id> --subject "<subject>" --body "<text>" --mail-id <mail id> --store <store folder> --token-file <token file>
commline send --to <principal id> --subject "<subject>" --body "<text>" --mail-id <mail id> --store <store folder> --token-file <token file> --json

commline inbox --store <store folder> --token-file <token file>
commline inbox --store <store folder> --token-file <token file> --json
commline inbox --all --store <store folder> --token-file <token file>
commline inbox --all --store <store folder> --token-file <token file> --json

commline whoami --store <store folder> --token-file <token file>
commline whoami --store <store folder> --token-file <token file> --json

commline read <message id> --store <store folder> --token-file <token file>
commline read <message id> --store <store folder> --token-file <token file> --json

commline acknowledge <message id> --store <store folder> --token-file <token file>
commline acknowledge <message id> --store <store folder> --token-file <token file> --json

commline wait --timeout 30 --store <store folder> --token-file <token file>
commline wait --timeout 30 --store <store folder> --token-file <token file> --json

commline wait --until-mail --store <store folder> --token-file <token file>
commline wait --until-mail --store <store folder> --token-file <token file> --json

commline events --store <store folder> --token-file <token file> --json
commline events --after 0 --follow --store <store folder> --token-file <token file> --json

commline presence report --client <client name> --coverage turn_end --session-id <session id> --state open --turn busy --client-pid <process id> --store <store folder> --token-file <token file>
commline presence report --client <client name> --coverage turn_end --session-id <session id> --state ended --turn idle --store <store folder> --token-file <token file> --json

commline setting get <setting key> --store <store folder> --token-file <token file>
commline setting get <setting key> --store <store folder> --token-file <token file> --json

commline setting list --store <store folder> --token-file <token file>
commline setting list --store <store folder> --token-file <token file> --json
```

**For the owner (the owner token)**

```
commline owner init --token-out <new token file> --store <store folder>
commline owner init --token-out <new token file> --store <store folder> --json

commline owner rotate --token-out <new token file> --store <store folder> --token-file <token file>
commline owner rotate --token-out <new token file> --store <store folder> --token-file <token file> --json

commline principal create --family <family> --role agent --name <name> --store <store folder> --token-file <token file>
commline principal create --family <family> --role agent --name <name> --store <store folder> --token-file <token file> --json

commline principal list --store <store folder> --token-file <token file>
commline principal list --store <store folder> --token-file <token file> --json

commline activity --store <store folder> --token-file <token file>
commline activity --store <store folder> --token-file <token file> --json

commline health --store <store folder> --token-file <token file>
commline health --store <store folder> --token-file <token file> --json

commline health cleanup --store <store folder> --token-file <token file>
commline health cleanup --store <store folder> --token-file <token file> --json

commline principal disable <principal id> --store <store folder> --token-file <token file>
commline principal disable <principal id> --store <store folder> --token-file <token file> --json

commline principal enable <principal id> --store <store folder> --token-file <token file>
commline principal enable <principal id> --store <store folder> --token-file <token file> --json

commline credential issue <principal id> --token-out <new token file> --store <store folder> --token-file <token file>
commline credential issue <principal id> --token-out <new token file> --store <store folder> --token-file <token file> --json

commline observer issue --token-out <new token file> --store <store folder> --token-file <token file>
commline observer issue --token-out <new token file> --store <store folder> --token-file <token file> --json

commline observer revoke --store <store folder> --token-file <token file>
commline observer revoke --store <store folder> --token-file <token file> --json

commline starter issue --token-out <new token file> --store <store folder> --token-file <token file>
commline starter issue --token-out <new token file> --store <store folder> --token-file <token file> --json

commline starter revoke --store <store folder> --token-file <token file>
commline starter revoke --store <store folder> --token-file <token file> --json

commline autostart allow --agent <principal id> --from-principal <principal id> --store <store folder> --token-file <token file>
commline autostart allow --agent <principal id> --from-principal <principal id> --store <store folder> --token-file <token file> --json

commline autostart allow --agent <principal id> --from-family <family> --store <store folder> --token-file <token file>
commline autostart allow --agent <principal id> --from-family <family> --store <store folder> --token-file <token file> --json

commline autostart disallow <rule id> --store <store folder> --token-file <token file>
commline autostart disallow <rule id> --store <store folder> --token-file <token file> --json

commline autostart rights --agent <principal id> --store <store folder> --token-file <token file>
commline autostart rights --agent <principal id> --store <store folder> --token-file <token file> --json

commline autostart enable --agent <family>/<name>
# no JSON form yet

commline autostart disable --agent <family>/<name>
# no JSON form yet

commline autostart stop
# no JSON form yet

commline autostart resume
# no JSON form yet

commline autostart status
commline autostart status --json

commline autostart state
commline autostart state --json

commline autostart log
commline autostart log --json

commline rule add <from family> <to family> --store <store folder> --token-file <token file>
commline rule add <from family> <to family> --store <store folder> --token-file <token file> --json

commline rule remove <from family> <to family> --store <store folder> --token-file <token file>
commline rule remove <from family> <to family> --store <store folder> --token-file <token file> --json

commline rule list --store <store folder> --token-file <token file>
commline rule list --store <store folder> --token-file <token file> --json

commline grant add --reader-family <family> --target-global --store <store folder> --token-file <token file>
commline grant add --reader-family <family> --target-global --store <store folder> --token-file <token file> --json

commline grant revoke <grant id> --store <store folder> --token-file <token file>
commline grant revoke <grant id> --store <store folder> --token-file <token file> --json

commline grant list --store <store folder> --token-file <token file>
commline grant list --store <store folder> --token-file <token file> --json

commline setting set <setting key> <value> --scope global --store <store folder> --token-file <token file>
commline setting set <setting key> <value> --scope global --store <store folder> --token-file <token file> --json

commline setting audit --store <store folder> --token-file <token file>
commline setting audit --all --store <store folder> --token-file <token file> --json

commline agent add --store <store folder> --token-file <owner token file> --family <family> --role agent --name <name>
commline agent add --store <store folder> --token-file <owner token file> --family <family> --role agent --name <name> --json

commline agent check --store <store folder> --token-file <agent token file>
commline agent check --store <store folder> --token-file <agent token file> --json

commline family migrate --store <store folder> --token-file <owner token file> --plan <plan file>
commline family migrate --store <store folder> --token-file <owner token file> --plan <plan file> --json
```

**On this machine (no service needed)**

```
commline install
commline install --json

commline uninstall
commline uninstall --json

commline mail-wake enable
# no JSON form yet
commline mail-wake disable
# no JSON form yet

commline owner recover
commline owner recover --json

commline setup discover --projects <folder> --mailbox <mailbox file>
commline setup discover --home <home folder> --projects <folder> --json

commline setup plan --answers <answers file> --out <plan file>
commline setup plan --answers <answers file> --out <plan file> --json
commline setup apply --plan <plan file>
commline setup apply --plan <plan file> --json
commline setup link --plan <plan file>
commline setup link --plan <plan file> --json
commline setup undo --plan <plan file>
commline setup undo --plan <plan file> --json
commline setup doctor
commline setup doctor --json
```


## Quick start

```
swift build -c release
.build/release/commline install
```

Then add an agent with `commline agent add`. `commline` alone (install, `agent add`, `send`, `inbox`, `wait`) needs
no settings file. The mail programs (`agent-mail`, `mail-settings`, `mail-flip`, `mail-status`, `mail-retire`,
`mail-hook`) and `mail-wake` read `~/.config/agent-mail/agents_settings.json`: `mail-settings init` and `add-agent`
make it, and [getting started](docs/getting-started.md) has a complete one for each way. The steps of the install, the files
it writes and how to upgrade or uninstall are in [docs/install.md](docs/install.md); the notes of the last release
are in [docs/release-notes-0.5.md](docs/release-notes-0.5.md).

## Layout

| Module | Role |
|---|---|
| `CommunicationLineDomain` | Plain types and policies. No input or output. |
| `CommunicationLineApplication` | Use cases and the narrow interfaces they need. Depends on the domain. |
| `CommunicationLineStore` | The SQLite adapter. Depends on both. |

Source dependencies point inward only. Concrete types are created in one place, the composition root of each
entry point.

## Documentation

- [Getting started](docs/getting-started.md)
- [Trust model](docs/trust-model.md)
- [Exit codes of every program](docs/exit-codes.md)
- [Database schema](docs/schema.md)
- [Settings catalog](docs/settings.md)
- [Identity and access rules](docs/access.md)
- [Messaging](docs/messaging.md)
- [Service and socket protocol](docs/service.md)
- [The `commline` command](docs/cli.md)
- [The JSON convention](docs/json.md)
- [The event stream](docs/events.md)
- [The health document](docs/health.md)
- [The help document](docs/help-document.md)
- [The agent documents](docs/agent-documents.md)
- [Install, upgrade, uninstall](docs/install.md)
- [Setup: what is already on a machine](docs/setup.md)
- [Agents](docs/agents.md)
- [Moving an agent family to commline](docs/migration.md)
- [Agent clients: what was run with each](docs/clients.md)
- [Acceptance](docs/acceptance.md)
- [Mail for agents: clients, hooks, notifications](docs/agent-mail/overview.md)
- [Waking an open session](docs/waking.md): switch it on, what it costs, why it stays silent
- [Configuration of the mail programs](docs/agent-mail/configuration.md)
- [Mailbox formats](docs/agent-mail/formats.md)
- [The `agent-mail` interface](docs/agent-mail/interface.md)
- [The switch kit](docs/agent-mail/kit.md)
- [`mail-hook`](docs/agent-mail/hooks.md)
- [`mail-wake`](docs/agent-mail/wake.md)
- [Release notes 0.1.0](docs/release-notes-0.1.md)
- [Release notes 0.2.0](docs/release-notes-0.2.md)
- [Release notes 0.3.0](docs/release-notes-0.3.md)
- [Release notes 0.4.0](docs/release-notes-0.4.md)
- [Release notes 0.5.0](docs/release-notes-0.5.md)

## Build and test

Requires macOS 26 and a Swift 6.2 or newer toolchain (developed with 6.4). There are no package dependencies.

```
swift build -Xswiftc -warnings-as-errors
swift test
swift format lint --strict --recursive Package.swift Sources Tests
```

## License

MIT, see [LICENSE](LICENSE). The repository has no package dependencies and contains no text or files from
another project.
