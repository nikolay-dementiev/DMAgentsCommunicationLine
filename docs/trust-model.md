# Trust model

One page: what the basic mode protects, what it does not, who can read what, and what is on the lock screen when
`mail-wake` runs. Read it before you give an agent a token.

## What the basic mode is

Every agent, every program of this project and the service run as your own account on your own Mac. There is no
separation between agents of one account. This is the only mode of this release.

## What it protects

- **Other accounts of the Mac.** Tokens are files at mode 0600 in folders at mode 0700, and the settings file is
  at mode 0600. Another account cannot read them. The store keeps only the SHA-256 digest of a token.
- **The rules inside the service**, for an agent that uses its own token: who it may send to, and what it may
  read. See [the access rules](access.md); they are enforced by the service and the database, not by the
  instruction files.
- **Message text in notifications.** `mail-wake` never reads the text, the sender or the subject of a message into
  a notification, its log, its state file, `status` or a child command line.

## What it does not protect

- **One agent from another.** An agent runs as you, so it can read the token file of any other agent and the
  owner token, and act in their name. Use the mode only for agents that trust each other.
- **The messages from whoever can read the store folder.** The messages are in the database of the store. Anyone
  who can read that folder reads them, whatever tokens say.
- **The names and counts of every family from an observer token.** It reads the list of principals and the
  health of the whole store, so whoever holds it sees the names and the number of waiting messages of every
  family, not only its own. The same is true of `mail-wake`, which holds one per family it watches.
- **The file mailbox from anyone who can write it.** A header line of the file mailbox names a sender and a
  recipient, and nothing proves it. Whoever can write the file can write any name.
- **A notification from a look-alike.** Any process of your account can forge a notification that looks like the
  one `mail-wake` shows. A notification is not authenticated.
- **Your account from itself.** Nothing here defends against a program that already runs as you.

## Who can read what

| Who | Reads | Does not read |
|---|---|---|
| An agent with its token | Its own inbox, and what a read grant lets it | Another agent's inbox, unless granted |
| The owner token | Everything the service holds, and every setting | Nothing is hidden from it |
| The observer token | `health` and the list of principals of every family, nothing else; each request is recorded under the actor `observer` | Messages, inboxes, settings |
| `mail-wake` | Counts of waiting mail, from the observer token and from the size and time of mailbox files | The text, sender or subject of a message |
| `mail-hook` | Counts of waiting mail for the agent of the bound folder | The prompt of the person and the text of the session |
| Another account of the Mac | Nothing | Tokens, the store, the settings file |
| Any other process of your account | Everything above, by reading the files | |

## What stands on the lock screen

`mail-wake` shows a macOS notification when mail waits for an agent that is not reachable. The notification is shown
by `/usr/bin/osascript`, so macOS attributes it to Script Editor, and the permission, the style and the Focus
rules are those of Script Editor.

- With `detail names` (the default) the notification holds the name of the agent and the number of waiting
  messages, and, when they are known, the name of the client and the folder it is bound to. **A locked screen may
  show agent names and folders.**
- With `detail minimal` it says only that mail waits and for how many agents. It builds no text from your folders
  or names. Choose it with `mail-wake detail minimal` when the names are private.
- It never holds the text, the sender or the subject of a message.

Each name and each count passes one filter: control characters and line breaks are dropped and the text is cut.
See [what the notification says](agent-mail/wake.md#what-the-notification-says) and
[the limits of what it can promise](agent-mail/wake.md#limits-of-what-it-can-promise).

## Where to read more

- [Identity and access rules](access.md): credentials, families, rules and read grants.
- [Getting started](getting-started.md): what each way needs and gives.
