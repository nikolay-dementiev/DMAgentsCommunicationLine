# Trust model

One page: what the basic mode protects, what it does not, who can read what, and what is on the lock screen when
`mail-wake` runs. Read it before you give an agent a token.

## What the basic mode is

Every agent, every program of this project and the service run as your own account on your own Mac. There is no
separation between agents of one account. This is the only mode of this release.

## What it protects

- **Other accounts of the Mac.** Tokens are files at mode 0600 in folders at mode 0700, and the settings file is
  at mode 0600. Another account cannot read them. The store keeps only the SHA-256 digest of a token. A file
  mailbox is not on this list: its rights are those the person gives it (see below).
- **The rules inside the service**, for an agent that uses its own token: who it may send to, and what it may
  read. See [the access rules](access.md); they are enforced by the service and the database, not by the
  instruction files.
- **Message text in notifications.** The text, the sender and the subject of a message never reach a notification,
  the log or state file of `mail-wake`, its `status` or a child command line.

## What it does not protect

- **One agent from another.** An agent runs as you, so it can read the token file of any other agent and the
  owner token, and act in their name. Use the mode only for agents that trust each other.
- **The messages from whoever can read the store folder.** The messages are in the database of the store. Anyone
  who can read that folder reads them, whatever tokens say.
- **The names and counts of every family from an observer token.** It reads the list of principals and the
  health of the whole store, so whoever holds it sees the names and the number of waiting messages of every
  family, not only its own. The same is true of `mail-wake`, which holds one per family it watches.
- **A file mailbox from any account that can reach it.** No program checks or sets the rights of a mailbox: they are
  those the person gives its file and its folders. Make the folder with mode 0700, as
  [getting started](getting-started.md) does; in a folder that lets others in, every account reads the mail.
- **The file mailbox from anyone who can write it.** A header line of the file mailbox names a sender and a
  recipient, and nothing proves it. Whoever can write the file can write any name.
- **A notification from a look-alike.** Any process of your account can forge a notification that looks like the
  one `mail-wake` shows. A notification is not authenticated.
- **The fact that mail changed, from any agent.** The event stream shows a caller that the store changed and when,
  never what or for whom, unless it may read the message.
- **Your account from itself.** Nothing here defends against a program that already runs as you.
- **The stop of all starts from your account.** The stop is a file in the store folder. `commline autostart
  resume` asks for the owner token, but any program that runs as you can delete the file, and then starts are
  admitted again.
- **The files of the runner from your account.** Any program that runs as you can read, change or delete the
  journal, the state and the log in the `start` folder of the store. A changed journal or state misleads the runner
  and the reader of the state; it admits no start, which only the service does.
- **What the limits of starts do not stop.** They stop mistakes and misled agents, not a hostile program of your
  account. Depth and roots bound an agent that reports its turns honestly: one that reports its turn over while it
  still works, or that ends its turn and is started again by its own background work, writes letters with a new
  root, and only the pair, agent and money limits stop it. Warmth is what a session says about itself, so a false
  report gives at most the warm limits instead of the cold ones, at the warm price. A sender that a start rule
  names can deepen the chain of its recipient, and then the letters of that turn start nobody. One family can fill
  the limits shared by all and hold the others back until the window passes.

## Waking

[Waking](waking.md) is off until you switch it on, and then adds these:

- **A letter can make a session take a turn that nobody watches**, with the permissions you gave that session.
  Who may cause it is on the screen you answer.
- **A session file gives away** the id of the session, the process of its client and the address of its inbox
  socket. Any program of your account can read it, and any such program could write into that socket without
  commline. Before it posts, commline checks that the socket is yours alone and that the program at its other end
  is the recorded process. It never reads the token of the socket.
- **The consent file can be changed by any program of your account.** It wakes nobody without a right to start,
  which only the owner token gives.
- **The line that is posted is not a documented interface** of the client.
- **A program that runs as you can go further.** An enabled agent names the process and socket of its session
  itself, so it could name another session of yours; and a program that makes itself a terminal and reads the owner
  token can answer `enable`.
- **A session that keeps working after its turn was reported over**, for example because another `Stop` hook
  continued it, can receive the line while it works.

## Who can read what

| Who | Reads | Does not read |
|---|---|---|
| An agent with its token | Its own inbox, and what a read grant lets it | Another agent's inbox, unless granted |
| The owner token | Health, principals, rules, grants, the activity log and every stored setting | The text of a message: the message operations refuse the owner token. It can still issue a new token for any principal, or a read grant, and whoever holds that reads the mail |
| The observer token | `health`, the list of principals of every family and the list of starts (agent ids, counts and times), nothing else; each request is recorded under the actor `observer` | Messages, inboxes, settings |
| The starter token | From `start.waiting`: for each enabled agent with pending letters that a start rule of the owner counts, its principal id, the kind of start, how many letters and when the oldest was sent; so whoever holds the token learns who has mail waiting and since when. From `start.reserve`: for a named agent and session, whether it may be started and why not, how many letters count, and whether the session is warm. It can reserve and report starts, within the limits the owner set. From `whoami`, its own kind. Each request is recorded under the actor `starter`. `commline-starter` holds it to [wake sessions](waking.md) | Messages, subjects, senders, inboxes, settings, names, families, the rules themselves |
| `mail-wake` | For a `commline` agent: counts, from the observer token. For a file agent: it opens the mailbox and reads it to count what is not handled; only the count leaves the program | Nothing of a message is kept or shown: no text, sender or subject |
| `mail-hook` | The mail of the agent of the bound folder, through the mail programs, to count it | The prompt of the person and the text of the session; the text of a message goes nowhere, the forced turn has a fixed text |
| Another account of the Mac | Nothing of the above. A file mailbox is as open as its folder: in a folder that lets others in, it reads the mail | Tokens, the store, the settings file |
| Any other process of your account | Everything above, by reading the files | |

## What stands on the lock screen

`mail-wake` shows a macOS notification when mail waits for an agent that is not reachable. It comes from
`commline.app`, which the install signs on your Mac only, so macOS knows it by name and keeps its permission,
style and Focus rules. The program and `mail-wake` pass each other files that only your account can read; like
every file of your account, another program that runs as you can change them.

- With `detail names` (the default) the notification holds the name of the agent and the number of waiting
  messages, and, when they are known, the name of the client and the folder it is bound to. **A locked screen may
  show agent names and folders.**
- With `detail minimal` it says only that mail waits and for how many agents. It builds no text from your folders
  or names. Choose it with `mail-wake detail minimal` when the names are private.
- When macOS hides previews, the title holds counts only.
- It never holds the text, the sender or the subject of a message. The window of a click holds names, families,
  counts and times only, and names them also with `detail minimal`.

Each name and each count passes one filter: control characters and line breaks are dropped and the text is cut.
See [what the notification says](agent-mail/wake.md#what-the-notification-says) and
[the limits of what it can promise](agent-mail/wake.md#limits-of-what-it-can-promise).

## Where to read more

- [Identity and access rules](access.md): credentials, families, rules and read grants.
- [Getting started](getting-started.md): what each way needs and gives.
