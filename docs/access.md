# Identity and access rules

Introduced in v0.1 and settled as of the v0.2 release. Basic mode: processes of the owner's account are mutually trusted,
so this layer keeps agents from acting as each other by mistake and from exceeding their rights. It does not
protect against a process that can read another agent's token or edit the database file.

## Credentials

- A token is 256 random bits from the system's secure generator, written as 43 characters of base64url
  without padding. It is returned once, when it is issued. The store keeps only its SHA-256 digest (64 hex
  characters) and the principal it belongs to.
- Four kinds exist: the owner's credential, a principal's credential, the observer credential and the
  starter credential. The owner has its own kind; an agent token is never accepted for an owner operation, and the owner's token is never a
  principal.
- The observer credential is for a program that is not an agent, such as a dashboard. It reads the `health`
  document, the `principal.list` result and the list of starts (`start.list`) and nothing else: every other operation is refused with a
  permission error, and no request of an observer changes anything. It is not a principal, so it has no
  inbox and nothing can be sent to it. The owner issues it with `commline observer issue --token-out <path>`
  (a new one replaces the old) and takes it back with `commline observer revoke`. Its requests are recorded in
  the activity log under the actor `observer`, a successful read included, so a dashboard that polls adds one
  record per poll.
- The starter credential belongs to `commline-starter`, the program that [wakes open sessions](waking.md). It
  may call `whoami`, `start.list`, `start.waiting`, `start.reserve` and `start.report` and nothing else; every other operation is refused with a permission error. The owner issues it
  with `commline starter issue --token-out <path>` and takes it back with `commline starter revoke`, with the same
  rules as the observer's. Its requests are recorded under the actor `starter`.
- A right to start says that letters of a principal or of a family may be a reason to start an agent. Only the
  owner gives it (`commline autostart allow`); a send rule or a read grant never does. An agent is never its own
  source, and a rule for its family does not count its own letters. A rule counts only letters stored after it was
  made. `commline autostart stop` refuses every start whatever the rights say, until
  `commline autostart resume`. Disabling a principal revokes the rules that name it, and enabling does not bring them back. These
  rights are used to [wake an open session](waking.md); no program of commline starts a closed one.
- `authenticate(token)` returns the owner, the observer, the starter or the principal. Three distinct errors say why it did not:
  `unknownToken`, `principalDisabled` and `tokenRevoked`. Digests are compared in constant time.
- The first owner credential is issued when none exists. Replacing it needs the current owner token; the old
  one is revoked. Two callers that race for the first credential, or rotate with the same token, cannot both
  succeed: one of them is refused with `ownerCredentialRequired`.
- Disabling a principal takes effect in the same transaction and revokes its credentials. Enabling it again
  never revives them: a new credential is required.
- Printing a token value shows `CredentialToken(redacted)`.

## Who acts

Every operation takes a token. The acting principal comes from the token, never from a value the caller
chooses. Settings reads use the family and id of the token's principal; the owner reads global values and
defaults. Changing a setting and reading its audit trail need the owner's token, and the audit actor of a
change is `owner`.

`whoami` answers for any token: a principal learns its own identity, pending count, listening state and
rights (the families it may send to and the read grants that apply to it now); the owner and the observer
learn their kind and the operations they may call. The answer never names another principal, and a grant is
shown by what it opens, never by who holds it. See the [whoami document](agent-documents.md#whoami).

## Principals

A principal has an immutable id, an immutable family, a display name, an enabled flag and an optional role.
The role is a free label, immutable too: it follows the rule of a display name, it is never empty, and it
gives no right. A family, a display name and a role must not contain control, format or line separator
characters, backticks, `@` or `$`. A principal created before this rule keeps its name, but a family whose
name holds such a character takes no new principal. Creating, disabling and enabling a principal are owner operations.

## Sending

- Within a family, sending is allowed.
- Across families it needs an owner send rule from the sender's family to the recipient's family. A rule in
  one direction does not allow the other.
- A disabled recipient never receives; the decision is `false`, so the failure is visible to the sender.
- A read grant never authorizes sending.

## Reading

A message is described by its sender, its original recipients and the sender's family. A principal can read it when it is:

1. the sender or an original recipient;
2. named by a read grant that is not revoked and not expired, either as a principal or by its family, **and**
   the grant's target covers the message.

A read grant names its reader and its target. The target says which mail the grant opens, and nothing else:

| Target | Opens |
|---|---|
| `principal` (an id) | the mail that principal sent or received |
| `family` (a name) | the mail sent by principals of that family |
| `global` | all mail; the owner has to ask for it explicitly, no grant defaults to it |

A disabled principal reads nothing. A grant expires at its expiry instant: reading at that instant is
refused. Observation does not acknowledge mail.

`canRead` and the policy trust the message description they are given. The code that sends and reads messages
must build it from the stored message, never from a request.

A principal that should follow its family's mail needs a grant on that family. Such a grant opens the mail
sent by members of the family; mail sent into it from another family is visible only to its recipients or
through another grant.

## Which settings a caller sees

`setting get` and `setting list` answer with the value that applies to the caller, found by one rule: its own
value, else its family's, else the global one, else the default. A principal sees only values stored for itself,
for its own family and the global one; it never sees a value stored for another family or another principal, and
`stored` is `null` for it. The owner sees every stored row of every scope with its subject. The observer token is
refused (`owner_required`). `setting audit`, the trail of changes, is the owner's alone.

`agent check` reads the instruction file and the mail command of one agent and a token file the caller names.
It needs the agent's own token, never the owner's or the observer's (`agent_required`), and it prints states and
line numbers, never the content of a file.

## Owner-only data

Send rules and read grants are read and changed only with the owner's token. A principal can ask only for
its own effective rights: its family, the families it may send to, and the grants that name it or its family.
