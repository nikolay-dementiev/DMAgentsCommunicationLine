import AgentMailShared
import AgentMailApplication
import AgentMailDomain
import Foundation

/// Appends one entry to a mailbox file. A seam so that tests can split a write in two.
public protocol EntryWriter: Sendable {
  /// `descriptor` is the mailbox, open for appending. The caller measured it, so a write goes to
  /// the same file even when the path names another one by now.
  func append(_ data: Data, to descriptor: Int32) throws
}

/// The whole entry goes out in one `write`, so a writer that ignores the lock (an old script, a
/// person at an editor) still cannot split it.
public struct SingleWriteEntryWriter: EntryWriter {
  public init() {}

  public func append(_ data: Data, to descriptor: Int32) throws {
    let written = data.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
    guard written == data.count else {
      throw ChannelError.unavailable("mailbox write failed: errno \(errno)")
    }
    guard fsync(descriptor) == 0 else {
      throw ChannelError.unavailable("mailbox fsync failed: errno \(errno)")
    }
  }
}

/// Answers `true` the first time only, for each value asked about.
private final class OneShot: @unchecked Sendable {
  private let lock = NSLock()
  private var used: Set<Int> = []
  func claim(_ value: Int = 0) -> Bool {
    lock.withLock { used.insert(value).inserted }
  }
}

/// The family's Markdown mailbox, read and written in its existing format.
public struct FileMailboxChannel: Channel {
  public let id: ChannelID = .file

  private let config: AgentSettings.FileChannel
  private let peers: [Peer]
  private let senderID: String?
  private let timeZone: TimeZone
  private let now: @Sendable () -> Date
  private let writer: any EntryWriter
  private let lockTimeout: TimeInterval
  private let complain: @Sendable (String) -> Void
  /// A cursor that cannot be used fails the channel instead of showing every entry.
  private let strictCursor: Bool
  private let missingCursorSaid = OneShot()
  private let cutEntrySaid = OneShot()

  public init(
    config: AgentSettings.FileChannel, peers: [Peer], senderID: String? = nil, timeZone: TimeZone,
    now: @escaping @Sendable () -> Date, writer: any EntryWriter = SingleWriteEntryWriter(),
    lockTimeout: TimeInterval = 5, strictCursor: Bool = false,
    complain: @escaping @Sendable (String) -> Void = { _ in }
  ) {
    self.strictCursor = strictCursor
    self.complain = complain
    self.config = config
    self.peers = peers
    self.senderID = senderID
    self.timeZone = timeZone
    self.now = now
    self.writer = writer
    self.lockTimeout = lockTimeout
  }

  public func deliver(_ mail: OutgoingMail, to peer: Peer) async throws -> DeliveryResult {
    guard let role = peer.role else {
      throw ChannelError.refused("peer \(peer.name) has no role tag, so no file identity")
    }
    if MailboxParser.containsHeaderLine(mail.body) {
      throw ChannelError.refused("a body line starting with '## ' would create a new entry")
    }
    func hasLineEnd(_ text: String) -> Bool {
      text.unicodeScalars.contains { $0 == "\n" || $0 == "\r" }
    }
    guard !hasLineEnd(mail.subject), !hasLineEnd(mail.tag) else {
      throw ChannelError.refused("tag and subject must be one line")
    }
    let entry = EntryFormatter.format(
      time: HeaderTime.string(from: now(), timeZone: timeZone), from: config.role, to: role,
      tag: mail.tag, subject: mail.subject, arrow: config.arrow, mailID: mail.mailID,
      route: mail.route.rawValue, senderID: senderID, body: mail.body)
    try requireMailbox()
    do {
      return try FlockLock.withLock(at: config.lock, timeout: lockTimeout) {
        let existing = try readMailbox()
        if existing.contains(where: { isDelivery(of: entry, by: $0) }) { return .alreadyThere }
        let raw = try NoFollow.readString(config.mailbox)
        // Carriage returns are left out of the comparison: a Swift string treats "\r\n" as one
        // character, so `hasSuffix("\n")` is false for a file that ends in CRLF.
        let scalars = raw.unicodeScalars.filter { $0 != "\r" }
        let separator =
          raw.isEmpty || scalars.suffix(2) == ["\n", "\n"]
          ? "" : (scalars.last == "\n" ? "\n" : "\n\n")
        try appendWhole(Data((separator + entry).utf8))
        return .delivered
      }
    } catch let error as ChannelError {
      throw error
    } catch {
      throw ChannelError.unavailable("file channel: \(error)")
    }
  }

  /// Whether `found` is the whole of `entry`. Only this sender's own entry counts, since another
  /// sender may use the same Mail-Id, and a cut one (a writer that died halfway) does not.
  private func isDelivery(of entry: String, by found: MailboxEntry) -> Bool {
    guard let wanted = MailboxParser.parse(entry).first, let header = wanted.header else {
      return false
    }
    return found.mailID == wanted.mailID && found.header?.from == header.from
      && found.header?.to == header.to && found.header?.tag == header.tag
      && found.header?.subject == header.subject && found.body == wanted.body
  }

  /// Appends `data`, or leaves the mailbox as long as it was: a part of an entry would be read as
  /// mail. Only bytes of this entry are taken back, so a line that a writer without the lock added
  /// meanwhile stays.
  private func appendWhole(_ data: Data) throws {
    // Creating a mailbox is a setup step outside the facade: an entry written to a file that
    // nobody reads (a typo in the path) would be mail lost without a sign.
    let descriptor: Int32
    do {
      descriptor = try NoFollow.open(config.mailbox, flags: O_RDWR | O_APPEND)
    } catch {
      throw ChannelError.unavailable("cannot open the mailbox \(config.mailbox): \(error)")
    }
    defer { close(descriptor) }
    let before = lseek(descriptor, 0, SEEK_END)
    guard before >= 0 else {
      throw ChannelError.unavailable("cannot measure the mailbox: errno \(errno)")
    }
    do {
      try writer.append(data, to: descriptor)
    } catch {
      if let left = partLeft(of: data, in: descriptor, after: before) {
        throw ChannelError.unavailable("\(error); \(left)")
      }
      throw error
    }
    guard isStillAtItsPath(descriptor) else {
      throw ChannelError.unavailable(
        "the mailbox was replaced while the entry was written: it is not in the file readers "
          + "see, send it again")
    }
  }

  private func isStillAtItsPath(_ descriptor: Int32) -> Bool {
    var open = stat()
    var named = stat()
    return fstat(descriptor, &open) == 0 && lstat(config.mailbox, &named) == 0
      && open.st_dev == named.st_dev && open.st_ino == named.st_ino
  }

  /// Removes what the failed append wrote; says why when it could not.
  private func partLeft(of data: Data, in descriptor: Int32, after before: off_t) -> String? {
    let added = lseek(descriptor, 0, SEEK_END) - before
    guard added > 0 else { return nil }
    let kept = "a part of the entry stays in the mailbox"
    guard added <= data.count else { return "\(kept): others wrote after it" }
    var tail = Data(count: Int(added))
    let read = tail.withUnsafeMutableBytes {
      pread(descriptor, $0.baseAddress, $0.count, before)
    }
    guard read == tail.count, data.starts(with: tail) else {
      return "\(kept): what follows the old end is not only this entry"
    }
    guard ftruncate(descriptor, before) == 0, fsync(descriptor) == 0 else {
      return "\(kept): errno \(errno)"
    }
    return nil
  }

  private func requireMailbox() throws {
    do {
      if try NoFollow.exists(config.mailbox) { return }
    } catch {
      throw ChannelError.unavailable("the mailbox cannot be used: \(error)")
    }
    throw ChannelError.unavailable("the mailbox \(config.mailbox) does not exist")
  }

  private func readMailbox() throws -> [MailboxEntry] {
    try readMailboxWithLineCount().entries
  }

  /// `unended` is true when the last line has no line end, as a write that stopped half way leaves it.
  private func readMailboxWithLineCount() throws -> (
    entries: [MailboxEntry], lines: Int, unended: Bool
  ) {
    try requireMailbox()
    let text = try NoFollow.readString(config.mailbox)
    // The count of `grep -c ''`: every LF byte, plus a last line that has no LF. A Swift string
    // would count "\r\n" as one character and miss the trailing line break.
    let bytes = Array(text.utf8)
    var lines = bytes.filter { $0 == 0x0A }.count
    let unended = bytes.last.map { $0 != 0x0A } ?? false
    if unended { lines += 1 }
    return (MailboxParser.parse(text), lines, unended)
  }

  /// The line of the newest header the role has read. A cursor that cannot be used shows every
  /// entry again and says so: hiding mail is the worse failure. A strict channel fails instead,
  /// for a caller that must not act on a doubt.
  private func cursor(lines: Int) throws -> Int {
    let present: Bool
    do {
      present = try NoFollow.exists(config.seen)
    } catch {
      return try everyEntry("cursor \(config.seen) cannot be read (\(error))")
    }
    guard present else {
      // Said once per channel: a waiting agent polls, and a cursor that was never written is a
      // state, not a new fault each time.
      if missingCursorSaid.claim() {
        complain("cursor \(config.seen) does not exist; every entry is shown")
      }
      return 0
    }
    let text: String
    do {
      text = try NoFollow.readString(config.seen)
    } catch {
      return try everyEntry("cursor \(config.seen) cannot be read (\(error))")
    }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.allSatisfy(\.isASCII), trimmed.allSatisfy(\.isNumber),
      let value = Int(trimmed)
    else {
      return try everyEntry("cursor \(config.seen) is not a line number")
    }
    if value > lines {
      return try everyEntry(
        "cursor \(config.seen) is \(value) but the mailbox has \(lines) lines")
    }
    return value
  }

  private func everyEntry(_ doubt: String) throws -> Int {
    guard !strictCursor else { throw ChannelError.unavailable(doubt) }
    complain("\(doubt); every entry is shown")
    return 0
  }

  public func pending() async throws -> [ChannelCopy] {
    let (entries, lineCount, unended) = try readMailboxWithLineCount()
    let cursor = try cursor(lines: lineCount)
    var lastMs = 0
    var copies: [ChannelCopy] = []
    for entry in entries where entry.line > cursor && isMine(entry) {
      let receivedMs = entry.header.flatMap { milliseconds($0.time) } ?? lastMs
      lastMs = receivedMs
      copies.append(copy(of: entry, receivedMs: receivedMs, body: nil))
    }
    if unended, let last = entries.last, copies.last?.reference == String(last.line),
      cutEntrySaid.claim(last.line)
    {
      complain(
        "the last line of \(config.mailbox) has no line end: the entry at line \(last.line) may be cut"
      )
    }
    return copies
  }

  public func readCopy(_ copy: ChannelCopy) async throws -> ChannelCopy {
    let entries = try readMailbox()
    guard let line = Int(copy.reference),
      let entry = entries.first(where: { $0.line == line && key(of: $0) == copy.key })
    else {
      throw ChannelError.unavailable("entry \(copy.key) is no longer at line \(copy.reference)")
    }
    return self.copy(of: entry, receivedMs: copy.receivedMs, body: entry.body)
  }

  /// Moves the cursor to the last addressed header of the unbroken run of handled entries.
  /// It is re-read under the lock and only ever moves forward.
  public func acknowledge(handled: LedgerSnapshot) async throws -> [ItemKey] {
    // Before the lock: taking it creates the lock's folder, and a missing mailbox creates nothing.
    try requireMailbox()
    do {
      return try FlockLock.withLock(at: config.lock, timeout: lockTimeout) {
        let (entries, lineCount, _) = try readMailboxWithLineCount()
        let current = try cursor(lines: lineCount)
        var target = current
        var acknowledged: [ItemKey] = []
        var blockedAt: Int?
        var handledBeyond = false
        for entry in entries where entry.line > current && isMine(entry) {
          if blockedAt != nil {
            if handled.contains(key(of: entry)) { handledBeyond = true }
            continue
          }
          guard handled.contains(key(of: entry)) else {
            blockedAt = entry.line
            continue
          }
          acknowledged.append(key(of: entry))
          if entry.header != nil { target = entry.line }
        }
        if target > current { try CursorStore.write(path: config.seen, line: target) }
        if let blockedAt, handledBeyond {
          throw ChannelError.unavailable(
            "the cursor waits at line \(target): the entry at line \(blockedAt) is not handled")
        }
        return acknowledged
      }
    } catch let error as ChannelError {
      throw error
    } catch {
      throw ChannelError.unavailable("file channel: \(error)")
    }
  }

  public func probe() async throws {
    _ = try readMailbox()
  }

  private func isMine(_ entry: MailboxEntry) -> Bool {
    guard let header = entry.header else { return true }
    return header.to == config.role
  }

  private func key(of entry: MailboxEntry) -> ItemKey {
    let key = entry.key
    return key.isPositional
      ? key : ItemKey(mailID: key.value, sender: entry.keySender(peers: peers))
  }

  private func copy(of entry: MailboxEntry, receivedMs: Int, body: String?) -> ChannelCopy {
    let peer = entry.header.flatMap { header in peers.first { $0.role == header.from } }
    return ChannelCopy(
      channel: .file, key: entry.key, reference: String(entry.line),
      from: peer?.name ?? entry.header?.from ?? "?", fromResolved: peer != nil,
      tag: entry.header?.tag ?? "", subject: entry.header?.subject ?? entry.headerLine,
      receivedMs: receivedMs, body: body, parsed: entry.header != nil,
      keySender: entry.keySender(peers: peers))
  }

  private func milliseconds(_ time: String) -> Int? {
    let parts = time.split(whereSeparator: { "- :".contains($0) }).compactMap { Int($0) }
    guard parts.count == 5 else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let components = DateComponents(
      year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4])
    return calendar.date(from: components).map { Int($0.timeIntervalSince1970 * 1000) }
  }
}

/// `<ROLE>.seen`: one decimal line number and a newline, the format `mail-seen.sh` writes.
enum CursorStore {
  static func write(path: String, line: Int) throws {
    try AtomicFile.replace(path: path, with: Data("\(line)\n".utf8), mode: 0o644)
  }
}
