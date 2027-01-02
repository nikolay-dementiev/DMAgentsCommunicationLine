# Agent clients: what was run with commline

Only what was run is in this table. Nothing here comes from a vendor's page. `not checked` is not a `no`.

The runs used a temporary store, temporary project folders and invented mail. Each client was the one installed on
macOS, signed in as its user, without a switch that allows every command.

- **Set up**: the client was wired by hand as the last column says.
- **Send, receive, reply**: the agent ran `commline` itself.
- **Told at turn end**: the client's own hook ran [`mail-hook`](agent-mail/hooks.md) and the agent took one more
  turn for waiting mail. For a client whose hook `mail-hook` has no format for, the answer is `does not`.

| Client | Version | Model | Date | Set up | Send | Receive | Reply | Told at turn end | What to do |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Claude Code | 2.1.357 | haiku | 2027-01-02 | works | works | works | not checked | works | [Claude Code](#claude-code) |
| Codex CLI | 0.160.0 | gpt-6-luna | 2027-01-02 | works | works | works | works | works | [Codex CLI](#codex-cli) |
| OpenCode | 2.5.1 | deepseek-v4.1-flash-free | 2027-01-02 | works | works | works | works | does not | [OpenCode](#opencode) |
| OpenCode with Ollama 0.40.26 | 2.5.1 | qwen3.5:9b, local | 2027-01-02 | works | works | works | works | does not | Not every run: [a local model](#opencode-with-a-local-model) |
| Antigravity CLI | 1.6.7 | its default | 2027-01-02 | not checked | not checked | not checked | not checked | does not | [Antigravity CLI](#antigravity-cli) |
| Copilot CLI | 1.0.129 | mai-code-2-flash | 2027-01-02 | works | works | works | works | works | [Copilot CLI](#copilot-cli) |
| Cursor CLI | 2026.04.17 | none | 2027-01-02 | not checked | not checked | not checked | not checked | not checked | The client was not signed in |

Two agents of two other vendors also wrote to each other: an OpenCode agent asked, a Copilot CLI agent answered,
and the first one read the answer.

## In every case

Add the agent with `commline agent add`, and put into the instruction file of the project the name of the agent
and the path of the instruction file that command made. Every client but Claude Code was given this in
`AGENTS.md`. Below is what each one needed besides.

## Claude Code

A `Stop` hook of [`mail-hook`](agent-mail/hooks.md), and a `mail-hook bind` of the project folder. Run with
`claude -p`. The terminal interface and the waiter were not checked. A reply as such was not run: the agent sent
a question and read the answer.

## Codex CLI

Its sandbox blocks the connection to the service. It needs the rule and the program `commline-agent`, which
`commline setup link` offers: see [Codex and its sandbox](setup.md#codex-and-its-sandbox). The command works only
when the program is written without quotes. Run with `codex exec`; the hook ran with the trust question skipped.
The terminal interface, the desktop app and `/hooks` trust were not checked.

## OpenCode

It ran `commline` with no sandbox in the way, so `commline-agent` was not needed. In these runs a project
`opencode.json` denied every shell command but `commline`. It has no hook that `mail-hook` answers, so it learns
of mail only when its instructions make it look.

## OpenCode with a local model

The same, and two things more: a provider entry for Ollama in the project's `opencode.json`, and a context window
larger than the default (`OLLAMA_CONTEXT_LENGTH=40960 ollama serve`; with the default the run failed).

The model did not copy the command well every time. The path of the program holds a space; in three earlier runs
the model changed the command, and the permission rule refused what it wrote. In the fourth run it read, answered
and acknowledged the mail.

## Antigravity CLI

`agy -p` read the instruction file and then refused to run the command: in this mode it cannot ask, and its
message names an allow rule under `permissions.allow` in its `settings.json`. That file is in the home folder and
was not written for this check. `mail-hook` has no format for its hook.

## Copilot CLI

Open the folders of the store and of `commline` to it (`--add-dir`) and allow the program,
both bare and in single quotes (`--allow-tool="shell(<path>:*)" --allow-tool="shell('<path>':*)"`; which of the two
it matched was not tried apart). It ran `commline` without `commline-agent`; its `--sandbox` was not checked.

For the turn-end notice the hook file was in the project's `.github/hooks/`, which `copilot -p` loads only with
`COPILOT_PROMPT_MODE_REPO_HOOKS=true` in a folder it trusts; the run used a temporary `COPILOT_HOME` that trusted
the project. `commline setup link` writes the personal hook file for this client; that was not run. In the hook run
the agent was told and listed its mail, then wrote its next commands with shell variables, which the allow rule
refused.
