/// The numbered schema steps of the product. Released versions never change; add a new step instead.
public enum SchemaMigrations {
  public static let all: [Migration] = [
    version1, version2, version3, version4, version5, version6, version7, version8,
    version9, version10, version11, version12, version13, version14,
  ]

  /// Version 1: stored settings and their append-only audit trail.
  private static let version1 = Migration(
    version: 1,
    statements: [
      """
      CREATE TABLE settings_values (
        key TEXT NOT NULL,
        scope TEXT NOT NULL CHECK (scope IN ('global', 'family', 'principal')),
        subject TEXT NOT NULL,
        value TEXT NOT NULL,
        PRIMARY KEY (key, scope, subject),
        CHECK ((scope = 'global') = (subject = ''))
      ) WITHOUT ROWID
      """,
      """
      CREATE TABLE settings_audit (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        at_ms INTEGER NOT NULL,
        actor TEXT NOT NULL CHECK (actor <> ''),
        key TEXT NOT NULL,
        scope TEXT NOT NULL CHECK (scope IN ('global', 'family', 'principal')),
        subject TEXT NOT NULL,
        old_value TEXT,
        new_value TEXT NOT NULL
      )
      """,
      "CREATE INDEX settings_audit_by_key ON settings_audit (key, id)",
      """
      CREATE TRIGGER settings_audit_no_update BEFORE UPDATE ON settings_audit
      BEGIN SELECT RAISE(ABORT, 'settings_audit is append-only'); END
      """,
      """
      CREATE TRIGGER settings_audit_no_delete BEFORE DELETE ON settings_audit
      BEGIN SELECT RAISE(ABORT, 'settings_audit is append-only'); END
      """,
    ])

  /// Version 2: principals, credential digests, owner read grants and cross-family send rules.
  private static let version2 = Migration(
    version: 2,
    statements: [
      """
      CREATE TABLE principals (
        id TEXT PRIMARY KEY CHECK (id <> ''),
        family TEXT NOT NULL CHECK (family <> ''),
        role TEXT NOT NULL CHECK (role IN ('head', 'agent')),
        display_name TEXT NOT NULL CHECK (display_name <> ''),
        enabled INTEGER NOT NULL CHECK (enabled IN (0, 1)),
        created_at_ms INTEGER NOT NULL
      ) WITHOUT ROWID
      """,
      """
      CREATE TRIGGER principals_identity_is_immutable BEFORE UPDATE OF id, family, role ON principals
      BEGIN SELECT RAISE(ABORT, 'a principal id, family and role never change'); END
      """,
      """
      CREATE TABLE credentials (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        digest TEXT NOT NULL UNIQUE CHECK (length(digest) = 64),
        kind TEXT NOT NULL CHECK (kind IN ('owner', 'principal')),
        principal_id TEXT REFERENCES principals (id),
        issued_at_ms INTEGER NOT NULL,
        revoked_at_ms INTEGER,
        CHECK ((kind = 'owner') = (principal_id IS NULL))
      )
      """,
      "CREATE INDEX credentials_by_principal ON credentials (principal_id)",
      """
      CREATE UNIQUE INDEX credentials_one_active_owner ON credentials (kind)
      WHERE kind = 'owner' AND revoked_at_ms IS NULL
      """,
      """
      CREATE TABLE read_grants (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        reader_kind TEXT NOT NULL CHECK (reader_kind IN ('principal', 'family')),
        reader TEXT NOT NULL CHECK (reader <> ''),
        target_kind TEXT NOT NULL CHECK (target_kind IN ('principal', 'family', 'global')),
        target TEXT NOT NULL CHECK ((target_kind = 'global') = (target = '')),
        expires_at_ms INTEGER,
        created_at_ms INTEGER NOT NULL,
        revoked_at_ms INTEGER
      )
      """,
      """
      CREATE TABLE send_rules (
        from_family TEXT NOT NULL CHECK (from_family <> ''),
        to_family TEXT NOT NULL CHECK (to_family <> ''),
        created_at_ms INTEGER NOT NULL,
        PRIMARY KEY (from_family, to_family),
        CHECK (from_family <> to_family)
      ) WITHOUT ROWID
      """,
    ])

  /// Version 3: messages and one delivery per recipient. A pending delivery cannot be deleted.
  private static let version3 = Migration(
    version: 3,
    statements: [
      """
      CREATE TABLE messages (
        seq INTEGER PRIMARY KEY AUTOINCREMENT,
        id TEXT NOT NULL UNIQUE CHECK (id <> ''),
        sender TEXT NOT NULL REFERENCES principals (id),
        subject TEXT NOT NULL,
        body TEXT NOT NULL,
        created_at_ms INTEGER NOT NULL
      )
      """,
      """
      CREATE TABLE deliveries (
        message_seq INTEGER NOT NULL REFERENCES messages (seq),
        recipient TEXT NOT NULL REFERENCES principals (id),
        state TEXT NOT NULL CHECK (state IN ('pending', 'acknowledged')),
        acknowledged_at_ms INTEGER,
        PRIMARY KEY (message_seq, recipient),
        CHECK ((state = 'acknowledged') = (acknowledged_at_ms IS NOT NULL))
      )
      """,
      "CREATE INDEX deliveries_by_recipient ON deliveries (recipient, state, message_seq)",
      """
      CREATE TRIGGER deliveries_pending_cannot_be_deleted
      BEFORE DELETE ON deliveries WHEN OLD.state = 'pending'
      BEGIN
        SELECT RAISE(ABORT, 'a pending delivery cannot be deleted');
      END
      """,
      """
      CREATE TRIGGER deliveries_acknowledged_is_final
      BEFORE UPDATE ON deliveries WHEN OLD.state = 'acknowledged'
      BEGIN
        SELECT RAISE(ABORT, 'an acknowledged delivery cannot be changed');
      END
      """,
      """
      CREATE TRIGGER deliveries_pending_only_becomes_acknowledged
      BEFORE UPDATE ON deliveries
      WHEN OLD.state = 'pending'
        AND (NEW.state <> 'acknowledged' OR NEW.message_seq <> OLD.message_seq
          OR NEW.recipient <> OLD.recipient)
      BEGIN
        SELECT RAISE(ABORT, 'a pending delivery can only be acknowledged');
      END
      """,
      """
      CREATE TRIGGER messages_with_a_pending_delivery_cannot_be_deleted
      BEFORE DELETE ON messages
      WHEN EXISTS (SELECT 1 FROM deliveries WHERE message_seq = OLD.seq AND state = 'pending')
      BEGIN
        SELECT RAISE(ABORT, 'a message with a pending delivery cannot be deleted');
      END
      """,
      """
      CREATE TRIGGER messages_cannot_be_replaced
      BEFORE INSERT ON messages
      WHEN EXISTS (SELECT 1 FROM messages WHERE seq = NEW.seq OR id = NEW.id)
      BEGIN
        SELECT RAISE(ABORT, 'a stored message cannot be replaced');
      END
      """,
      """
      CREATE TRIGGER deliveries_cannot_be_replaced
      BEFORE INSERT ON deliveries
      WHEN EXISTS (
        SELECT 1 FROM deliveries WHERE message_seq = NEW.message_seq AND recipient = NEW.recipient)
      BEGIN
        SELECT RAISE(ABORT, 'a stored delivery cannot be replaced');
      END
      """,
      """
      CREATE TRIGGER messages_are_immutable
      BEFORE UPDATE ON messages
      BEGIN
        SELECT RAISE(ABORT, 'a message cannot be rewritten');
      END
      """,
    ])

  /// Version 4: the activity log. Records are never updated; they are deleted only while the
  /// retention gate is open, which only the retention path of the service opens.
  private static let version4 = Migration(
    version: 4,
    statements: [
      """
      CREATE TABLE activity (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        at_ms INTEGER NOT NULL,
        actor TEXT NOT NULL CHECK (actor <> ''),
        operation TEXT NOT NULL CHECK (operation <> ''),
        outcome TEXT NOT NULL CHECK (outcome <> ''),
        targets TEXT NOT NULL
      )
      """,
      "CREATE INDEX activity_by_time ON activity (at_ms)",
      """
      CREATE TABLE activity_retention_gate (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        open INTEGER NOT NULL CHECK (open IN (0, 1))
      )
      """,
      "INSERT INTO activity_retention_gate (id, open) VALUES (1, 0)",
      """
      CREATE TRIGGER activity_no_update BEFORE UPDATE ON activity
      BEGIN SELECT RAISE(ABORT, 'activity is append-only'); END
      """,
      """
      CREATE TRIGGER activity_delete_only_by_retention BEFORE DELETE ON activity
      WHEN (SELECT open FROM activity_retention_gate WHERE id = 1) = 0
      BEGIN SELECT RAISE(ABORT, 'activity is deleted only by retention'); END
      """,
      """
      CREATE TRIGGER activity_cannot_be_replaced BEFORE INSERT ON activity
      WHEN NEW.id IS NOT NULL AND EXISTS (SELECT 1 FROM activity WHERE id = NEW.id)
      BEGIN SELECT RAISE(ABORT, 'a stored activity record cannot be replaced'); END
      """,
    ])

  /// Version 5: the settings audit trail gets the same guard as the activity log. `INSERT OR
  /// REPLACE` deletes the old row without firing the delete trigger, so an insert may not reuse a
  /// stored id.
  private static let version5 = Migration(
    version: 5,
    statements: [
      """
      CREATE TRIGGER settings_audit_cannot_be_replaced BEFORE INSERT ON settings_audit
      WHEN NEW.id IS NOT NULL AND EXISTS (SELECT 1 FROM settings_audit WHERE id = NEW.id)
      BEGIN SELECT RAISE(ABORT, 'a stored audit record cannot be replaced'); END
      """
    ])

  /// Version 6: in a BEFORE INSERT trigger `NEW.id` is -1 when the insert gives no id, so a stored
  /// row with id -1 made the replace guards of versions 4 and 5 abort every ordinary insert. No row
  /// can be stored with id -1 any more: the insert that tries it is rolled back.
  private static let version6 = Migration(
    version: 6,
    statements: [
      """
      CREATE TRIGGER activity_id_is_never_minus_one AFTER INSERT ON activity
      WHEN NEW.id = -1
      BEGIN SELECT RAISE(ABORT, 'an activity record cannot have the id -1'); END
      """,
      """
      CREATE TRIGGER settings_audit_id_is_never_minus_one AFTER INSERT ON settings_audit
      WHEN NEW.id = -1
      BEGIN SELECT RAISE(ABORT, 'an audit record cannot have the id -1'); END
      """,
    ])

  /// Version 7: a kept count of the pending deliveries of each recipient, so the inbox quota is one
  /// primary-key read inside the send transaction and not a walk over the recipient's pending rows.
  /// Triggers keep it in step with `deliveries`; a pending delivery can only be added or
  /// acknowledged (version 3), so those two are the only changes to follow.
  private static let version7 = Migration(
    version: 7,
    statements: [
      """
      CREATE TABLE pending_counts (
        recipient TEXT PRIMARY KEY CHECK (recipient <> ''),
        count INTEGER NOT NULL CHECK (count >= 0)
      ) WITHOUT ROWID
      """,
      """
      INSERT INTO pending_counts (recipient, count)
      SELECT recipient, COUNT(*) FROM deliveries WHERE state = 'pending' GROUP BY recipient
      """,
      """
      CREATE TRIGGER deliveries_count_a_new_pending AFTER INSERT ON deliveries
      WHEN NEW.state = 'pending'
      BEGIN
        INSERT INTO pending_counts (recipient, count) VALUES (NEW.recipient, 1)
        ON CONFLICT (recipient) DO UPDATE SET count = count + 1;
      END
      """,
      """
      CREATE TRIGGER deliveries_count_an_acknowledged AFTER UPDATE ON deliveries
      WHEN OLD.state = 'pending' AND NEW.state = 'acknowledged'
      BEGIN
        UPDATE pending_counts SET count = count - 1 WHERE recipient = OLD.recipient;
      END
      """,
    ])

  /// Version 8: the read-only credential of a program that watches the service. It has a table of
  /// its own because it is not a principal, and `credentials` ties every non-owner credential to
  /// one. At most one is live; issuing a new one revokes the one before, which stays as a row so
  /// that its token is reported as revoked and not as unknown.
  private static let version8 = Migration(
    version: 8,
    statements: [
      """
      CREATE TABLE observer_credential (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kind TEXT NOT NULL DEFAULT 'observer' CHECK (kind = 'observer'),
        digest TEXT NOT NULL UNIQUE CHECK (length(digest) = 64),
        issued_at_ms INTEGER NOT NULL,
        revoked_at_ms INTEGER
      )
      """,
      """
      CREATE UNIQUE INDEX observer_credential_one_live ON observer_credential (kind)
      WHERE revoked_at_ms IS NULL
      """,
    ])

  /// Version 9: the Mail-Id, a name a sender gives a message and keeps for it. Every message has
  /// one; an old message takes its own id. It is unique per sender, so two senders may use the same
  /// one. SQLite cannot add a NOT NULL column without a default, and a rebuild of `messages` would
  /// have to carry the foreign keys and triggers of `deliveries` with it, so the column is added
  /// and a trigger refuses a row without it. Old messages are filled while the immutability trigger
  /// is dropped, and it is created again with the same body before the migration ends.
  private static let version9 = Migration(
    version: 9,
    statements: [
      "ALTER TABLE messages ADD COLUMN mail_id TEXT",
      "DROP TRIGGER messages_are_immutable",
      "UPDATE messages SET mail_id = id",
      """
      CREATE TRIGGER messages_are_immutable
      BEFORE UPDATE ON messages
      BEGIN
        SELECT RAISE(ABORT, 'a message cannot be rewritten');
      END
      """,
      """
      CREATE TRIGGER messages_need_a_mail_id
      BEFORE INSERT ON messages
      WHEN NEW.mail_id IS NULL OR NEW.mail_id = ''
      BEGIN
        SELECT RAISE(ABORT, 'a message needs a Mail-Id');
      END
      """,
      "CREATE UNIQUE INDEX messages_by_sender_and_mail_id ON messages (sender, mail_id)",
    ])

  /// Version 10: a role is a free label and gives no right. What a principal with the role `head`
  /// could read, the whole mail of its family, becomes a grant first. The column carried a CHECK
  /// that SQLite cannot drop, so a new column takes the labels and the name; a rebuild of
  /// `principals` would break the foreign keys that point at it.
  private static let version10 = Migration(
    version: 10,
    statements: [
      """
      INSERT INTO read_grants
        (reader_kind, reader, target_kind, target, expires_at_ms, created_at_ms, revoked_at_ms)
      SELECT 'principal', id, 'family', family, NULL, created_at_ms, NULL
      FROM principals WHERE role = 'head' ORDER BY created_at_ms, id
      """,
      "ALTER TABLE principals ADD COLUMN label TEXT CHECK (label IS NULL OR label <> '')",
      "UPDATE principals SET label = role",
      "DROP TRIGGER principals_identity_is_immutable",
      "ALTER TABLE principals DROP COLUMN role",
      "ALTER TABLE principals RENAME COLUMN label TO role",
      """
      CREATE TRIGGER principals_identity_is_immutable BEFORE UPDATE OF id, family, role ON principals
      BEGIN SELECT RAISE(ABORT, 'a principal id, family and role never change'); END
      """,
    ])

  /// Version 11: what the client session of each principal last said about itself, one row each.
  private static let version11 = Migration(
    version: 11,
    statements: [
      """
      CREATE TABLE presence (
        principal TEXT PRIMARY KEY REFERENCES principals (id) CHECK (typeof(principal) = 'text'),
        client TEXT NOT NULL CHECK (typeof(client) = 'text' AND length(client) BETWEEN 1 AND 40),
        coverage TEXT NOT NULL
          CHECK (typeof(coverage) = 'text' AND coverage IN ('wakes', 'turn_end', 'none')),
        session_id TEXT NOT NULL
          CHECK (typeof(session_id) = 'text' AND length(CAST(session_id AS BLOB)) BETWEEN 1 AND 200),
        state TEXT NOT NULL CHECK (typeof(state) = 'text' AND state IN ('open', 'ended')),
        turn TEXT NOT NULL CHECK (typeof(turn) = 'text' AND turn IN ('busy', 'idle')),
        client_pid INTEGER CHECK (
          client_pid IS NULL OR (typeof(client_pid) = 'integer' AND client_pid BETWEEN 1 AND 99999)),
        client_pid_start_ms INTEGER
          CHECK (client_pid_start_ms IS NULL OR typeof(client_pid_start_ms) = 'integer'),
        reported_at_ms INTEGER NOT NULL CHECK (typeof(reported_at_ms) = 'integer'),
        CHECK ((client_pid IS NULL) = (client_pid_start_ms IS NULL)),
        CHECK (state = 'ended' OR client_pid IS NOT NULL)
      ) WITHOUT ROWID
      """
    ],
    expectedColumns: [
      "presence": [
        "principal", "client", "coverage", "session_id", "state", "turn", "client_pid",
        "client_pid_start_ms", "reported_at_ms",
      ]
    ])

  /// Version 12: a position for every message and every acknowledgement, so that a reader can follow
  /// the changes of the store in one order and resume from the last position it handled. The rows are
  /// written by triggers in the statement that makes the change, so no path can forget one.
  ///
  /// Mail from before: a message is keyed by the running maximum of the clocks of the messages up to
  /// it (the clock of the Mac may step back, and messages keep the order of `seq`); an acknowledgement
  /// by the later of its own time and the key of its message. `rank` puts a message before an
  /// acknowledgement of the same key, which a comparison of the kind names would do the wrong way
  /// round.
  ///
  /// Guards: an event is never changed, and is deleted only with its message (the trigger on
  /// `messages` does it). A given position is refused when a row already has it, as the guards of
  /// versions 4 to 6 do; the value of `NEW.position` in a BEFORE INSERT trigger is not defined when
  /// the insert gives none, so no guard may abort on it. A position below the highest stored one is
  /// refused after the insert. A position above it only leaves a gap. The reuse of a deleted highest
  /// position would need code that names a position, and none does after the backfill.
  private static let version12 = Migration(
    version: 12,
    statements: [
      """
      CREATE TABLE events (
        position INTEGER PRIMARY KEY AUTOINCREMENT,
        kind TEXT NOT NULL CHECK (kind IN ('message', 'acknowledged')),
        message_seq INTEGER NOT NULL,
        recipient TEXT,
        CHECK ((kind = 'acknowledged') = (recipient IS NOT NULL))
      )
      """,
      """
      WITH keyed AS (
        SELECT seq, MAX(created_at_ms) OVER (
          ORDER BY seq ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS key
        FROM messages),
      items AS (
        SELECT key, 0 AS rank, seq, '' AS who, 'message' AS kind, NULL AS recipient FROM keyed
        UNION ALL
        SELECT MAX(d.acknowledged_at_ms, keyed.key), 1, d.message_seq, d.recipient, 'acknowledged',
          d.recipient
        FROM deliveries d JOIN keyed ON keyed.seq = d.message_seq WHERE d.state = 'acknowledged')
      INSERT INTO events (position, kind, message_seq, recipient)
      SELECT ROW_NUMBER() OVER (ORDER BY key, rank, seq, who), kind, seq, recipient FROM items
      """,
      "CREATE INDEX events_by_message ON events (message_seq)",
      """
      CREATE TRIGGER events_of_a_new_message AFTER INSERT ON messages
      BEGIN
        INSERT INTO events (kind, message_seq) VALUES ('message', NEW.seq);
      END
      """,
      """
      CREATE TRIGGER events_of_an_acknowledgement AFTER UPDATE ON deliveries
      WHEN OLD.state = 'pending' AND NEW.state = 'acknowledged'
      BEGIN
        INSERT INTO events (kind, message_seq, recipient)
        VALUES ('acknowledged', NEW.message_seq, NEW.recipient);
      END
      """,
      """
      CREATE TRIGGER events_of_a_deleted_message AFTER DELETE ON messages
      BEGIN
        DELETE FROM events WHERE message_seq = OLD.seq;
      END
      """,
      """
      CREATE TRIGGER events_are_never_changed BEFORE UPDATE ON events
      BEGIN SELECT RAISE(ABORT, 'an event is never changed'); END
      """,
      """
      CREATE TRIGGER events_live_as_long_as_their_message BEFORE DELETE ON events
      WHEN EXISTS (SELECT 1 FROM messages WHERE seq = OLD.message_seq)
      BEGIN SELECT RAISE(ABORT, 'an event is deleted only with its message'); END
      """,
      """
      CREATE TRIGGER events_cannot_be_replaced BEFORE INSERT ON events
      WHEN EXISTS (SELECT 1 FROM events WHERE position = NEW.position)
      BEGIN SELECT RAISE(ABORT, 'a stored event cannot be replaced'); END
      """,
      """
      CREATE TRIGGER events_never_go_back AFTER INSERT ON events
      WHEN NEW.position < 1 OR NEW.position < (SELECT MAX(position) FROM events)
      BEGIN SELECT RAISE(ABORT, 'a position is never below one that is stored'); END
      """,
    ],
    expectedColumns: ["events": ["position", "kind", "message_seq", "recipient"]])

  /// Version 13: the credentials of programs, the observer's and the starter's, in one table, so
  /// that there is one path of authentication for them. Every observer row moves, the revoked ones
  /// too, so that an old token is still reported as revoked. The old table goes.
  private static let version13 = Migration(
    version: 13,
    statements: [
      """
      CREATE TABLE program_credentials (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kind TEXT NOT NULL CHECK (kind IN ('observer', 'starter')),
        digest TEXT NOT NULL UNIQUE CHECK (length(digest) = 64),
        issued_at_ms INTEGER NOT NULL,
        revoked_at_ms INTEGER
      )
      """,
      """
      CREATE UNIQUE INDEX program_credentials_one_live ON program_credentials (kind)
      WHERE revoked_at_ms IS NULL
      """,
      """
      INSERT INTO program_credentials (id, kind, digest, issued_at_ms, revoked_at_ms)
      SELECT id, kind, digest, issued_at_ms, revoked_at_ms FROM observer_credential
      """,
      "DROP TABLE observer_credential",
      """
      CREATE TABLE start_rules (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        agent TEXT NOT NULL REFERENCES principals (id),
        source_kind TEXT NOT NULL CHECK (source_kind IN ('principal', 'family')),
        source TEXT NOT NULL CHECK (source <> ''),
        kind TEXT NOT NULL CHECK (kind = 'wake'),
        created_at_ms INTEGER NOT NULL,
        revoked_at_ms INTEGER,
        after_seq INTEGER NOT NULL CHECK (after_seq >= 0),
        CHECK (NOT (source_kind = 'principal' AND source = agent))
      )
      """,
      """
      CREATE UNIQUE INDEX start_rules_one_live ON start_rules (agent, source_kind, source, kind)
      WHERE revoked_at_ms IS NULL
      """,
    ],
    expectedColumns: [
      "program_credentials": ["id", "kind", "digest", "issued_at_ms", "revoked_at_ms"],
      "start_rules": [
        "id", "agent", "source_kind", "source", "kind", "created_at_ms", "revoked_at_ms",
        "after_seq",
      ],
    ])

  /// Version 14: the starts of agents, which mail each has seen, and where a letter comes
  /// from. A letter stored before this step has no depth, so it is never a reason to start anyone.
  private static let version14 = Migration(
    version: 14,
    statements: [
      """
      CREATE TABLE starts (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        agent TEXT NOT NULL REFERENCES principals (id),
        kind TEXT NOT NULL CHECK (kind = 'wake'),
        session_id TEXT NOT NULL CHECK (session_id <> ''),
        client_pid INTEGER NOT NULL,
        client_pid_start_ms INTEGER NOT NULL,
        reserved_at_ms INTEGER NOT NULL,
        warmth TEXT NOT NULL CHECK (warmth IN ('warm', 'cold')),
        reserved_cents INTEGER NOT NULL CHECK (reserved_cents >= 0),
        used_cents INTEGER CHECK (used_cents >= 0),
        depth INTEGER NOT NULL CHECK (depth >= 0),
        posted_at_ms INTEGER,
        activity_at_ms INTEGER,
        ended_at_ms INTEGER,
        outcome TEXT CHECK (
          outcome IN ('turn_ended', 'session_ended', 'process_gone', 'not_posted')),
        shown_through INTEGER,
        -- How many letters were a reason.
        letters INTEGER NOT NULL DEFAULT 0 CHECK (letters >= 0),
        CHECK ((ended_at_ms IS NULL) = (outcome IS NULL))
      )
      """,
      "CREATE UNIQUE INDEX starts_one_open ON starts (agent) WHERE ended_at_ms IS NULL",
      "CREATE INDEX starts_by_time ON starts (reserved_at_ms)",
      // The newest start of each agent.
      "CREATE INDEX starts_by_agent ON starts (agent)",
      // The greatest mark of an agent: mail at or under it was seen by one of its starts.
      "CREATE INDEX starts_by_mark ON starts (agent, shown_through)",
      // Kept with the start: the pair limit must hold after a letter is deleted.
      """
      CREATE TABLE start_senders (
        start_id INTEGER NOT NULL REFERENCES starts (id) ON DELETE CASCADE,
        sender TEXT NOT NULL,
        PRIMARY KEY (start_id, sender)
      ) WITHOUT ROWID
      """,
      // No foreign key to the start: a root keeps its count after an old start is deleted.
      """
      CREATE TABLE start_roots (
        start_id INTEGER NOT NULL,
        root INTEGER NOT NULL,
        charged INTEGER NOT NULL CHECK (charged IN (0, 1)),
        -- The letter that brought the root into the start; 0 for the roots of its reasons.
        brought_by INTEGER NOT NULL,
        PRIMARY KEY (start_id, root)
      ) WITHOUT ROWID
      """,
      "CREATE INDEX start_roots_charged ON start_roots (root) WHERE charged = 1",
      "CREATE INDEX start_roots_by_root ON start_roots (root)",
      "ALTER TABLE messages ADD COLUMN depth INTEGER CHECK (depth >= 0)",
      "ALTER TABLE messages ADD COLUMN origin_start INTEGER REFERENCES starts (id)",
      "CREATE INDEX messages_by_origin ON messages (origin_start) WHERE origin_start IS NOT NULL",
      "ALTER TABLE presence ADD COLUMN turn_ended_at_ms INTEGER",
    ],
    expectedColumns: [
      "starts": [
        "id", "agent", "kind", "session_id", "client_pid", "client_pid_start_ms",
        "reserved_at_ms", "warmth", "reserved_cents", "used_cents", "depth", "posted_at_ms",
        "activity_at_ms", "ended_at_ms", "outcome", "shown_through", "letters",
      ],
      "start_senders": ["start_id", "sender"],
      "start_roots": ["start_id", "root", "charged", "brought_by"],
      "messages": [
        "seq", "id", "sender", "subject", "body", "created_at_ms", "mail_id", "depth",
        "origin_start",
      ],
      "presence": [
        "principal", "client", "coverage", "session_id", "state", "turn", "client_pid",
        "client_pid_start_ms", "reported_at_ms", "turn_ended_at_ms",
      ],
    ])
}
