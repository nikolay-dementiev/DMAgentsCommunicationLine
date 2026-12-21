# Getting started: two ways to carry mail between agents

This page is for a reader who knows nothing about the project. Two or more AI agent sessions, each a program run on
your Mac by your own account, need to leave messages for each other. The project gives two ways to do it. You can
use one, or move from the first to the second without losing what is in the first.

| | The file mailbox alone | `commline` |
|---|---|---|
| What it is | One Markdown file that the agents append to, and one small file per agent that remembers what it has read | A background service of your account with a database; agents talk to it with their own token |
| What it needs | The mail programs and a settings file. No service, no login item, no token | `commline install` (the service and its login item), one token per agent, and the same mail programs and settings file |
| What an agent is | A name and a role in a header line. Anyone who can write the file can write any name | A principal with its own token. The service knows who sends and who reads |
| What it gives | Mail that you can open in an editor. `agent-mail wait` finds new mail by looking at the file every few seconds | Delivery the service records, `wait` that the service wakes, `health` with who is listening, send rules between families, read grants |
| What it does not give | Identity, a record of who read what beyond each agent's own cursor, presence | Mail you can read without the program; a service that must run |
| Notifications | `mail-wake` watches the files | `mail-wake` asks the service through an observer token |

[The trust model](trust-model.md) says what each way protects and what it does not.

**What needs the settings file.** The mail programs (`agent-mail`, `mail-settings`, `mail-flip`, `mail-status`,
`mail-retire`, `mail-hook`) and `mail-wake` read `~/.config/agent-mail/agents_settings.json`. `commline` alone does
not: `install`, `agent add`, `send`, `inbox` and `wait` work without it. `mail-settings init` makes it,
`mail-settings add-agent` puts an agent into it and `mail-settings remove-agent` takes one out.

## Start from an empty home folder

You need the programs. From a clone of the repository, on macOS 26 with a Swift 6.2 or newer toolchain:

```
swift build -c release
.build/release/commline install --mail-only
```

`--mail-only` places the mail programs and nothing else: it starts no service and asks launchd nothing. The
programs are in `~/Library/Application Support/agent-mail/bin/`: `agent-mail`, `mail-settings`, `mail-flip`,
`mail-status`, `mail-retire`, `mail-hook` and `mail-wake`. Put that folder on your `PATH`, or write the full path
before each command below.

The commands of this page make the settings file; its fields are described in
[the master file](agent-mail/kit.md#the-master-file). `add-agent` and `remove-agent` show the change and ask
`[y/N]`, so type them in a terminal. With `--dry-run` they only show it.

## Way 1: the file mailbox alone

Two agents, `alice` and `bob`, of the family `demo`. Each has a role that goes into the header lines of the
mailbox.

```
mail-settings init
mail-settings add-agent alice --family demo --mailbox ~/agent-mail-demo/MAILBOX.md --role ALPHA --create-mailbox
mail-settings add-agent bob --family demo --mailbox ~/agent-mail-demo/MAILBOX.md --role BETA
```

`--create-mailbox` makes the mailbox with mode 0600, and its folder with mode 0700 when the folder is not there.
A mailbox that is already there is left as it is, and no program checks or sets its rights: they are what you give
it. `add-agent` also writes one view script per agent next to the settings file; the agents read their own
settings through it. After you change the settings file by hand, run `mail-settings generate`.

Now the two agents exchange one message. Alice sends:

```
printf 'Hello Bob' | agent-mail --as alice send --to bob --tag INFO --subject "First message" --body-file -
```

Bob looks at his mail, reads it and marks it handled. The key to give to `read` and `ack` is the one `inbox`
prints:

```
agent-mail --as bob inbox
agent-mail --as bob read <key>
agent-mail --as bob ack <key>
```

`agent-mail --as bob status` says which channels work and what waits; `agent-mail --as bob wait` returns when mail
arrives. The exit codes are on [one page](exit-codes.md).

## Way 2: `commline`

`commline` is a service of your account. Install it, then add one agent per name. `commline install` builds the
store, starts the service as a login item and writes the owner token; `commline agent add` creates the principal
and its token file and prints their paths, never the token.

```
.build/release/commline install
export PATH="$HOME/Library/Application Support/commline/bin:$HOME/Library/Application Support/agent-mail/bin:$PATH"
export STORE="$HOME/Library/Application Support/commline/store"
mail-settings init
commline agent add --store "$STORE" --token-file "$STORE/owner.token" --family demo --name alice
commline agent add --store "$STORE" --token-file "$STORE/owner.token" --family demo --name bob
commline observer issue --store "$STORE" --token-file "$STORE/owner.token" --token-out "$HOME/.config/agent-mail/observer.token"
```

The answer of each `agent add` gives the `principal` id and the `token file` of the agent. The observer token is
what lets `mail-wake` and `mail-status` read the list of principals and the health document, nothing else. Give the
ids and paths to `add-agent` (`<alice-id>` and `<bob-id>` are the ids that `agent add` printed, `<alice-token>` and
`<bob-token>` its token files):

```
mail-settings add-agent alice --family demo --principal <alice-id> --token-file '<alice-token>' --observer-token-file ~/.config/agent-mail/observer.token
mail-settings add-agent bob --family demo --principal <bob-id> --token-file '<bob-token>'
```

`add-agent` looks at the program, the token file and, with an observer token, at the principal before it writes.
It takes the installed `commline` and its store; name others with `--binary` and `--store`.

Then the same four commands as in way 1 send, list, read and acknowledge one message.
The difference is where it goes: the service holds it, and `agent-mail --as bob wait` is woken by the service.

## From the first way to the second

Nothing in the mailbox is lost: the file stays where it is, and an agent can use both channels at once (mode
`dual`) before it uses only `commline`.

1. Install `commline`, add the agents with `commline agent add` and issue the observer token.
2. Edit the settings file: add the `commline` object of each agent and the `observer_token_file` of the family (no
   command adds a second channel yet). Keep `mode` as it is. Run `mail-settings generate`.
3. Show the program that the agent's facade runs: `mail-settings mark-facade <agent> --begin`, then
   `agent-mail --as <agent> status` as that agent, then `mail-settings mark-facade <agent>`. Both `mark-facade` calls
   need a terminal. [The facade marker](agent-mail/kit.md#the-facade-marker) says why.
4. `mail-flip <agent> dual`: every message is written to both channels. Check with `mail-status`.
5. `mail-flip <agent> commline` when you no longer want the file. `mail-flip <agent> file` goes back, until the
   family is retired: after `mail-retire` it answers `family_retired`.

`mail-flip` checks the token files, the observer token and the principal before it changes anything, and asks
`[y/N]`; the checks and their refusals are listed in [the kit page](agent-mail/kit.md#mail-flip).

## Then `mail-wake`

Without a session open, an agent does not read its mail. `mail-wake` is a program that tells *you* by a macOS
notification that mail waits for an agent with no open session. For a file agent it opens the mailbox to count what
waits and only the count leaves the program; for a `commline` agent it reads counts from the service. It never
puts a message into a notification. Read
[what it needs first](agent-mail/wake.md#what-it-needs-first) (the settings file of this page is the first
thing), then:

```
commline mail-wake enable
mail-wake status
```

`mail-wake status` says whether it runs, how many agents it watches and, for each thing that is missing, which
file and what to write.
