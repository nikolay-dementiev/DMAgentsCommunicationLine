# Install, upgrade and uninstall

Status: settled as of the v0.2 release. The label and the paths below are working names.

```
commline install   [--home <folder>] [--mail-only]
commline uninstall [--home <folder>] [--delete-data]
```

`--home` names the home folder to work in. Without it, the home folder of the caller is used. Every path
below is relative to that folder, nothing outside it is written or removed, and no service of another home
is stopped (see "Which service is stopped").

Both commands run under your own account and refuse an effective user id of 0. There is no `sudo` and
no extra operating system account. On macOS the service is a LaunchAgent of the logged-in user.

## What `install` does

In this order:

1. Checks that `commline` and `commline-service` sit in the folder of the running `commline`, and that the
   [mail programs](#the-mail-programs) do too and may be placed. A refusal here writes nothing and stops no
   service.
2. If a service is loaded and it is the one of this home, unloads it. A loaded service of another home, or
   an answer of launchd that cannot be read, stops the install before it writes anything.
3. Creates the folders and the database, and migrates the schema.
4. Copies the two programs, and the resource bundles named `CommunicationLine_*.bundle` that sit next to
   them (the service reads its defaults from one), into the program folder. A file is written next to
   its target and renamed over it, so a reader never sees half a file.
5. Writes the LaunchAgent plist.
6. Writes the manifest.
7. Loads the plist with `launchctl bootstrap gui/<uid>`. The install never unloads the service of another
   home to make room for its own: in that case it has already failed at step 2.
8. Waits up to 15 seconds for the service to answer a request on its socket. A listener that only accepts
   a connection, or answers with something that is not a response, does not count. The probe is a request
   without a token, which the service refuses and records in its activity log. A service that never starts
   fails the install with a non-zero status and an error that names the service log.
9. If `owner.token` does not exist yet, issues the owner credential and writes it there. The command
   prints the path of the file, never the token. Steps 8 and 9 share the same 15 seconds: connecting,
   sending and waiting for the answer all stop at one deadline, so a service that stops answering cannot
   hold the install.
10. Places the mail programs and their manifest.

## Install a ready build

A release may carry a ready build for macOS 26. It is not signed through Apple's developer program and not notarised:
the release page says how to download it with `curl` or `gh`, and how to check it. Do not download it with a browser.

```
tar -xzf commline-<version>-macos.tar.gz
./commline-<version>-macos/commline install
```

The same command upgrades an earlier installation. To set up with [PROMPT.md](../PROMPT.md) from a ready build, skip
its build step and use the `commline` of the unpacked folder.

## The mail programs

`agent-mail`, `mail-settings`, `mail-flip`, `mail-status`, `mail-retire`, `mail-hook` and `mail-wake` are placed
into `Library/Application Support/agent-mail/bin/`. Each prints the release it belongs to with `--version`.
[`mail-hook`](agent-mail/hooks.md) does nothing until you add an entry for it to a client.
[`mail-wake`](agent-mail/wake.md) does nothing until you run `commline mail-wake enable`; both `install` and
`install --mail-only` end by printing that command.

Both forms also assemble `commline.app`, the program [`mail-wake`](agent-mail/wake.md#the-notification-program)
shows notifications with, from `commline-notifier` beside the other programs, sign it for this Mac and list its
files in the mail manifest. `uninstall` removes the listed files and the files the two programs write there, and
names what else it left. A file of the bundle that was changed, or a `commline.app` no install placed, is left and
the install says so. A release without the bundle neither upgrades nor removes it: uninstall with this release
first when you go back.

`install --mail-only` places only them. It asks launchd nothing, loads no login item and writes no store, token, LaunchAgent or
command file.

The installed `commline` has no mail programs beside it, so `install` run by it leaves them as they are.
To upgrade them, run `install` of the new release from the folder it was built or unpacked into; the
installed `commline` says that it left them.

If writing one of them fails, the message says what is already installed and to run the same command again,
which finishes them.

The install records what it placed in `commline-mail-manifest.json`. Over its own install it replaces each
program by writing a new file and renaming it over the old one, so a running `agent-mail wait` goes on and
still wakes. It never writes, moves or removes the mail data: state folders, mailboxes, settings. A program
that was rebuilt or replaced by hand after the install is replaced by the next install, and removed by
uninstall, without a copy: keep your own build elsewhere.

The install writes nothing and says why when it finds a symbolic link, or anything that is not a plain file
or folder, where it would write, or a `commline-mail-manifest.json` it cannot read or did not write.

### Taking over an install made by hand

Mail programs that were put there by hand, with no `commline-mail-manifest.json`, are taken over only when
the install is exactly this:

- `bin/` is a folder, not a link, that holds the five programs as plain files and nothing else (a
  `.DS_Store` is something else);
- `manifest.txt` beside it has the five lines `<sha256>  <name>`, and may have lines that start with
  `commit ` and `built `;
- every program has the hash its line names.

Anything else is refused: the message lists every difference, nothing is written, and the way forward is to
move the `agent-mail` folder aside and install again. There is no option to force it. The mail data of an
`agent-mail` folder that was moved aside moves with it, so move it back afterwards.

A take-over first copies the five programs into a new folder `rollback-<yyyyMMdd-HHmmss>` (UTC, mode 0700)
beside `bin/`, records their hashes in the mail manifest, and moves `manifest.txt` into that folder. A run
that stops half way is finished by running the same command again. To go back, copy the programs from that
folder into `bin/`; `mail-hook`, which the install by hand did not have, can then be removed together with
the hook entries that name it.

`mail-hook` and `mail-wake` are not part of an install made by hand. A file at `bin/mail-hook` or
`bin/mail-wake` that the mail manifest does not list is never overwritten: the install is refused until it is moved
aside. An installer of a release without them refuses a mail manifest that names them.

## What it writes

| Path | Mode | Content |
|---|---|---|
| `Library/Application Support/commline/bin/commline` | 0755 | the command |
| `Library/Application Support/commline/bin/commline-service` | 0755 | the service |
| `Library/Application Support/commline/bin/CommunicationLine_*.bundle/` | as copied | resource bundles the service reads |
| `Library/Application Support/commline/store/` | 0700 | the store folder |
| `Library/Application Support/commline/store/commline.sqlite` (+ `-wal`, `-shm`) | 0600 | the database |
| `Library/Application Support/commline/store/commline.sock` | 0600 | the service socket |
| `Library/Application Support/commline/store/service.log` | 0600 | standard output and error of the service |
| `Library/Application Support/commline/store/owner.token` | 0600 | the owner token, created once with `O_EXCL` |
| `Library/Application Support/commline/manifest.json` | 0600 | every file and registration the install made |
| `Library/LaunchAgents/com.commline.service.plist` | 0644 | the LaunchAgent |
| `Library/Application Support/agent-mail/` | 0700 when the install makes it | the mail folder |
| `Library/Application Support/agent-mail/bin/<mail program>` | 0755 | the mail programs |
| `Library/Application Support/agent-mail/notifier/commline.app` | 0700 folder around it | the notification program, signed on this Mac |
| `Library/Application Support/agent-mail/notifier/exchange/` | 0700, files 0600 | what `mail-wake` and the notification program hand each other |
| `Library/Application Support/agent-mail/commline-mail-manifest.json` | 0600 | the mail programs, their hashes and the rollback folders |
| `Library/Application Support/agent-mail/rollback-*/` | 0700 | only after a take-over: the programs and `manifest.txt` as they were |
| `.claude/commands/commline-<name>.md` | 0600 | a mail command, only when `agent add --client claude-code` wrote one |

The plist has the label `com.commline.service`. It runs `commline-service <store folder>` at load, restarts it
after a crash but not after a clean stop (`KeepAlive` with `SuccessfulExit` false), and sends both logs to
`service.log`. It has no environment and no token.

The manifest is JSON with `version`, `files` (absolute paths), `folders` (absolute paths of folders
removed with everything inside), `registrations` (`{launchAgent: {label, userID}}`) and `storeFolder`. The
store folder is never listed in `files`: it holds the data.

The mail manifest is JSON with `version`, `product_version`, `programs` (`name`, `sha256`) and `rollbacks`
(`folder`, `files`). It holds names, never paths. The mode of a folder that is already there is not changed.

## Upgrade

Running `install` again is an upgrade. It replaces the programs, the bundles, the plist and the manifest,
runs any pending migration (step 3) and starts the service again. It keeps the database and `owner.token`,
so pending mail survives and no second owner credential is issued. If the service has an owner credential
but `owner.token` is missing, the install stops with an error and does not replace the credential.

### Copy the store first

A release that changes the schema cannot be undone on the same store: an older service refuses a newer schema.
0.5.0 moves the store from schema 12 to 14, which 0.4.0 refuses. The copy made before the install is the only way back. The store runs
with a write-ahead log, so `cp` of `commline.sqlite` alone loses the mail that is still only in the log. Use the
SQLite backup command, which is part of macOS, while the service runs. The folder is private because the copy
holds the mail:

```
mkdir -m 700 "$HOME/commline-backup" && \
/usr/bin/sqlite3 "$HOME/Library/Application Support/commline/store/commline.sqlite" ".backup '$HOME/commline-backup/commline.sqlite'" && \
/usr/bin/sqlite3 "$HOME/commline-backup/commline.sqlite" "PRAGMA integrity_check; PRAGMA user_version;"
```

The block stops at the first command that fails. A folder `commline-backup` that is already there stops it on
purpose, so that a second run never writes over a copy you made earlier: use another folder name.

The last command prints `ok` and then the schema version of the store you copied (12 for 0.4.0).

### Going back to the previous release

Going back from 0.5.0 to 0.4.0, first switch waking off with `commline autostart disable --all`: 0.4.0 knows
nothing of the program that wakes.

1. Run `commline uninstall` of the release you want to leave. It stops the service, removes the programs and the
   mail programs, and keeps the store.
2. Move `commline.sqlite` **together with its `-wal` and `-shm` files** out of the store folder, and put the
   copy in its place:

   ```
   mkdir -m 700 "$HOME/commline-store-new" && \
   mv "$HOME/Library/Application Support/commline/store"/commline.sqlite* "$HOME/commline-store-new/" && \
   cp "$HOME/commline-backup/commline.sqlite" "$HOME/Library/Application Support/commline/store/commline.sqlite" && \
   chmod 600 "$HOME/Library/Application Support/commline/store/commline.sqlite"
   ```

   This block stops at the first failure too: a `commline-store-new` that is already there stops it before
   anything is moved, so use another name for it.

3. Run `install` of the previous release from the folder it was built or unpacked into.

The two other files go too because the log belongs to the main file it was written for: an old main file with a
newer log is a damaged store. Everything after the copy is lost: messages, and every agent added after it (its
token file stays in `store/agents/` and names a principal that no longer exists; remove it).

## Which service is stopped

launchd knows the service by one label, `com.commline.service`, for the whole account, so the loaded service
may belong to another home. Before `install`, `uninstall` and `owner recover` stop it, they run
`launchctl print gui/<uid>/com.commline.service` and compare its `path` line with the plist of this home
and its `program` line with the `commline-service` of this home. Symbolic links are resolved on both sides.

- Both are the files of this home: the command stops the service.
- No service is loaded: there is nothing to stop.
- Either line names another file: the command fails before it writes, removes or stops anything. The error
  names the loaded plist, the loaded program and this home.
- The answer cannot be read, because `launchctl print` fails for a reason other than a missing service, or
  does not show exactly one `path` line and one `program` line: the command fails in the same way, with an
  error that says what failed. macOS does not promise the format of this output.

A command only ever acts on the home it was given, so running it with another `--home` changes or removes
that other installation. If the loaded service may be stopped, stop it yourself and run the command again:

```
launchctl bootout gui/<uid>/com.commline.service
```

That service stays stopped until it is loaded again with its plist, the one the error named:

```
launchctl bootstrap gui/<uid> '<plist>'
```

A path is compared as it is written when its file no longer exists. A home that is reached through a link,
and has lost its plist or its program while its service is loaded, is therefore refused as another home; the
same two commands apply.

## Uninstall

`commline uninstall` stops the service of this home if it is loaded (`launchctl bootout`). It asks launchd
which service is loaded before it counts any mail, and again right before it stops it. Then it removes
exactly what the manifest lists:
the plist, the programs, the bundles, the command files and the manifest itself, which goes last so that an
interrupted run can be repeated. It never removes a path the manifest does not list. The manifest is only a
list: uninstall refuses (and removes nothing) when an entry is not one the install writes (the programs, the plist,
a `commline-*.md` command, a `CommunicationLine_*.bundle` under the program folder, the store folder) or is a
symbolic link. It keeps the store folder, with the database and all
tokens, and prints its path.

From a kept store folder it removes the files of the runner of starts: the named files of its `start` folder, and
that folder when nothing else is in it. A link in place of the folder is left alone. The stop file
`autostart.stop` stays with the store, so starts that were stopped are still stopped after the next install.

`uninstall` first ends the program that [wakes sessions](waking.md) and removes its consent, token and session
files; when it cannot end it, it removes no file and says so. Before you install 0.4.0 or an older version over
this one, run `commline autostart disable --all`: those versions know nothing of that program.

`--delete-data` also removes the store folder, but only when no delivery is pending. It counts the pending
mail before it changes anything and again after the service has stopped. If any mail is pending it refuses,
prints the count and removes nothing. Acknowledge the mail first, or keep the data. If mail arrives while the service is stopping, the
command refuses after the service was stopped; run `commline install` to start it again.

After it has stopped the launchd job, `--delete-data` takes the service's own instance lock
(`commline.lock` in the store folder) and keeps it until the store is gone, so no service can start
between the last count and the removal. If a service still holds the lock (one started by hand, or one
that launchd started again) the command refuses and removes nothing; stop that service and run it again.
The store is removed before the manifest, so a failed `--delete-data` can be repeated.

Uninstall also removes the mail programs that `commline-mail-manifest.json` lists, then that manifest, and
`bin/` when it is then empty. It keeps the mail data and every rollback folder, and prints the rollback
folders. Without that manifest it removes no mail program. A mail manifest it cannot trust, or a link where a
listed program should be, refuses the whole uninstall before anything is removed or stopped. The mail
programs go before the files of commline. A file uninstall did not place keeps `bin/`, and a later install
goes through.
Uninstall cannot edit the configuration of a client: remove the hook entries that name `mail-hook` yourself.

After `install --mail-only`, uninstall removes only the mail programs. It asks launchd about one thing: when the
login item of `mail-wake` has a plist here, it runs `commline mail-wake disable` first, and stops without removing
anything when that fails.
`--delete-data` is then refused: it deletes the store of commline, which this install does not have. A store
kept by an earlier uninstall is deleted by `install` and then `uninstall --delete-data`.

Installing again on a kept store reuses the database and the owner token.

## Recovering the owner token

If `owner.token` is lost, or install failed after the credential was issued but before the file was
written, run:

```
commline owner recover [--home <folder>]
```

It needs no token and no network. It ends by loading the LaunchAgent plist of this home, so it reads that
file first: it must start this home's `commline-service` with this home's store, otherwise, or if it cannot be
read, the command exits 1 before it changes anything, and `commline install --home <folder>` rewrites the plist
(with the token file missing, that install ends by asking for `commline owner recover`; run it with the same
`--home`). If launchd already runs what the old plist named, install first fails and names the `launchctl bootout`
command to run before installing again.
It stops the service of this home if it is loaded (a loaded service of
another home makes it fail before it changes anything), revokes every live owner credential in the
database, issues a new one, writes it to `owner.token` at mode 0600 (replacing the file) and starts the
service again. It prints the path, never the token. The previous owner token stops working; agent tokens
are not touched. It refuses to run as root and when commline is not installed. If it fails after the
service was stopped, run it again; it is safe to repeat. Anyone who can read the store folder can already
do this, so it adds no access that the account does not have. The recovery is not recorded in the
activity log.

## Trust in this release

The basic mode has no separation between agents of one account. [The trust model](trust-model.md) says
what it protects, what it does not and who can read what.

## Exit statuses

The statuses are on [the exit codes page](exit-codes.md#commline): 0 on success, 1 on any failure with the reason on
standard error, 2 for a usage error.

With `--json`, `install`, `uninstall` and `owner recover` print one document on success, and one error document
on standard error on failure, see [the JSON convention](json.md#host-commands).

When launchd is involved, the message says what launchd did and whether the service runs:

- After the service was stopped and a later step failed, the message ends by saying that the service of this home
  was stopped and is not running, and that `commline install` starts it again. This holds for `install`,
  `uninstall` and `owner recover`.
- When launchd could not start the service, the message names the service, the plist and launchd's own reason, and
  says that the programs and the plist are written and the service is not running.
- When `owner recover` has replaced the token and then cannot start the service, the message says that the new
  owner token is in its file, so nothing is lost, and that `commline install` starts the service.
- When launchd cannot be run, or its answer cannot be read, the command says so and that nothing was changed.
