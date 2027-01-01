# Waking an open session

An agent reads its mail when something makes it take a turn. Waking is the something: when a letter waits and
the agent's session is open and silent, commline puts one fixed line into that session:

> Mail is waiting. Run your mail command.

Nothing about the mail is in the line. A closed session is never opened. Waking is off until you switch it on,
for one agent at a time.

## What it needs

- Claude Code. Other clients cannot be woken.
- A commline mailbox bound to the agent's folder with [`mail-hook`](agent-mail/hooks.md), with every hook entry
  that page gives. An agent that also has a file mailbox cannot be switched on.
- Settings that let the session be reached: `disableAllHooks`, `allowManagedHooksOnly` and a
  `crossSessionInbound` of `hold` or `refuse` stop `enable`, which names the file that says so.

## Switch it on

```
commline autostart enable --agent <family/name>
```

It needs a terminal. It shows who can wake the agent (its own family unless you name others with
`--from-family` or `--from-principal`), how often at most, and what that means for your plan, and does nothing
until you type `yes`. Then it records your consent, gives those senders the right to wake the agent, issues the
token of the program that wakes (`commline-starter`) and loads that program as the LaunchAgent
`com.commline.starter`.

A session that is open already is woken after its next turn; one you resume, too. Until then `status` says so. Mail
that was sent before `enable` wakes nobody: a right counts only letters stored after it was given.

A wake is not immediate: a session is woken only after about 2 minutes of silence, so that one its person is still
working in is left alone, and a letter waits at least 1 minute. Keep the session open.

## Look

```
commline autostart status
```

One line for each agent that is switched on: its state, why, and what to do. `commline autostart log` says what
was started and what it reserved, `commline setup doctor` looks for what keeps waking from working, and
`mail-wake`, when it is on, stays silent while waking handles the mail and tells you when it does not.

## Switch it off

```
commline autostart stop
commline autostart disable --agent <family/name>
commline autostart disable --all
```

`stop` refuses every start at once and keeps your setup; `commline autostart resume` lifts it. `disable` takes
back what `enable` made for the agent; rights you gave by hand with `autostart allow` stay and are named. After
the last agent the program that wakes is ended and its token revoked. Disabling a principal, `setup undo` and
`commline uninstall` leave no consent behind. Without the service, name the agent by its id or use `--all`. `uninstall`
keeps the store, and the rights to start stay in it: they wake nobody, the next `enable` shows them, and
`autostart disallow` removes them.

## Cost

Each wake is a turn of that session. It takes from the limit of your plan, or is billed when usage credits are
on. A wake soon after the last turn of the session costs less than one after a longer pause, when the client reads
the whole conversation again. The screen of `enable` says how long "soon" is and what each is counted with; in the
[settings](settings.md) the two are called warm and cold (`starts.warm_window`, `starts.price.warm`,
`starts.price.cold`). commline limits how often it wakes, per agent and for all agents, over 5 hours and 7 days
(`limits.starts.*`). They are weights for admission,
not a ceiling for a bill: a letter that asks for real work costs more than the wake.

## When it stays silent

`status` names the reason. The common ones:

| Reason | Why nothing is posted |
|---|---|
| `no_session`, `no_turn_yet` | No open session has finished a turn since waking was switched on |
| `turn_open`, `turn_failed`, `interrupted` | The session is working, or its last turn did not end normally |
| `background_work` | The turn left a program running in background. Any such program counts, a development server too, so a session that keeps one is not woken |
| `two_sessions` | The agent has more than one open session, and commline does not choose |
| `permission_checks_off` | The session runs without permission checks, so nobody would be asked about anything a letter leads to |
| `no_socket`, `unsafe_socket`, `other_process`, `session_changed` | The address of the session is gone, is not private to you, or is held by another program |
| `limit` | The limits above are used up |
| `not_handled`, `no_activity`, `late`, `unresolved` | The line was posted, or the mail waited long, and the letters are still there |

A session is quiet when the hook of commline saw its turn end. If another `Stop` hook of yours makes the same
turn go on after that, the line can arrive while the session still works; the client then takes it up when it
can.

The way a session is woken is not documented by the vendor of the client and can end with an update. Then the
mail waits, the state says why, and nothing else is tried.

## What it keeps

In the folder `start` of the store folder, readable by your account only: your consent (`consent.json`), the
token of the program that wakes (`starter.token`), one file for each session of a switched on agent
(`sessions/`), the state and a log. See [the trust model](trust-model.md#waking) for what these give away.
