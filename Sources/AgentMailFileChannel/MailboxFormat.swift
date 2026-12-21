import AgentMailDomain
import CryptoKit
import Foundation

/// A header the parser understood: `## YYYY-MM-DD HH:MM [FROM -> TO: TAG] subject`.
public struct MailboxHeader: Sendable, Equatable {
  public let time: String
  public let from: String
  public let to: String
  public let tag: String
  public let subject: String
}

/// One `## ` entry of a mailbox file. Line numbers count from 1, as `grep -n` does.
public struct MailboxEntry: Sendable, Equatable {
  public let line: Int
  public let headerLine: String
  /// `nil` for a header the parser could not read: shown as unparsed, never dropped.
  public let header: MailboxHeader?
  public let mailID: String?
  public let route: String?
  /// The writer's claim of its commline principal id, used only to join its two copies.
  public let senderID: String?
  public let body: String

  /// The sender part of the item key, the value a commline copy of the same message has: the peer
  /// whose role the header names; else, when the entry claims a principal id, the peer of that id
  /// or the id itself; else the header's name.
  public func keySender(peers: [Peer]) -> String {
    if let header, let peer = peers.first(where: { $0.role == header.from }) { return peer.name }
    if let senderID { return peers.first { $0.principalID == senderID }?.name ?? senderID }
    return header?.from ?? "?"
  }

  public var key: ItemKey {
    if let mailID { return ItemKey(mailID: mailID) }
    return ItemKey(filePosition: line, headerHash: MailboxParser.hash8(headerLine))
  }
}

public enum MailboxParser {
  // Immutable after initialisation; Regex is not Sendable only because of its generic output.
  nonisolated(unsafe) private static let headerPattern =
    #/^## (\d{4}-\d{2}-\d{2} \d{2}:\d{2}) \[(.+?) (?:->|→) ([^:\]]+?): (.+?)\] ?(.*)$/#

  /// `value` when it has the form of a principal id. Anything else could name a peer, or carry
  /// control characters into the output, so it is no claim at all.
  static func principalID(_ value: String) -> String? {
    UUID(uuidString: value) == nil ? nil : value
  }

  /// The lines of a text as `grep -n` counts them: split on the LF byte only. A CR LF pair is one
  /// `Character` in Swift, so splitting on `Character` would merge two lines; a trailing CR is
  /// dropped from each line.
  public static func lines(of text: String) -> [String] {
    text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { scalars in
      var view = scalars
      if view.last == "\r" { view = view.dropLast() }
      return String(String.UnicodeScalarView(view))
    }
  }

  /// True for a line the legacy scripts would take for a header: it starts with the bytes `## `.
  /// Tested on bytes, because a combining mark after the space changes the `Character`.
  public static func startsHeader(_ line: String) -> Bool {
    line.utf8.starts(with: "## ".utf8)
  }

  /// True when a body has a line that would start a new entry.
  public static func containsHeaderLine(_ body: String) -> Bool {
    lines(of: body).contains(where: startsHeader)
  }

  /// Every line that starts with `## ` is an entry; its body runs to the next such line.
  public static func parse(_ text: String) -> [MailboxEntry] {
    var lines = lines(of: text)
    if lines.last == "" { lines.removeLast() }
    var entries: [MailboxEntry] = []
    var index = 0
    while index < lines.count {
      guard startsHeader(lines[index]) else {
        index += 1
        continue
      }
      let start = index
      index += 1
      while index < lines.count, !startsHeader(lines[index]) { index += 1 }
      entries.append(
        entry(line: start + 1, headerLine: lines[start], rest: lines[(start + 1)..<index]))
    }
    return entries
  }

  private static func entry(
    line: Int, headerLine: String, rest: ArraySlice<String>
  ) -> MailboxEntry {
    var header: MailboxHeader?
    if let match = try? headerPattern.firstMatch(in: headerLine) {
      header = MailboxHeader(
        time: String(match.1), from: String(match.2), to: String(match.3), tag: String(match.4),
        subject: String(match.5))
    }
    var body = Array(rest)
    var mailID: String?
    var route: String?
    var senderID: String?
    // The Mail-Id has a fixed place, the line right after the header, and is a UUID: a body that
    // quotes a `Mail-Id:` line gives the entry none.
    if let first = body.first, first.hasPrefix("Mail-Id: ") {
      let fields = first.dropFirst("Mail-Id: ".count).split(separator: " ")
      if let id = fields.first, UUID(uuidString: String(id)) != nil {
        mailID = String(id).lowercased()
        route = fields.dropFirst().first { $0.hasPrefix("route=") }.map { String($0.dropFirst(6)) }
        senderID = fields.dropFirst().first { $0.hasPrefix("sender=") }
          .flatMap { principalID(String($0.dropFirst(7))) }
        body.removeFirst()
      }
    }
    while let last = body.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
      body.removeLast()
    }
    while let head = body.first, head.trimmingCharacters(in: .whitespaces).isEmpty {
      body.removeFirst()
    }
    return MailboxEntry(
      line: line, headerLine: headerLine, header: header, mailID: mailID, route: route,
      senderID: senderID, body: body.joined(separator: "\n"))
  }

  /// The first 8 hex digits of the SHA-256 of a header line.
  public static func hash8(_ headerLine: String) -> String {
    SHA256.hash(data: Data(headerLine.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
  }
}

public enum EntryFormatter {
  /// The text of one entry, starting at its header and ending with a newline.
  public static func format(
    time: String, from: String, to: String, tag: String, subject: String, arrow: String,
    mailID: String, route: String, senderID: String? = nil, body: String
  ) -> String {
    let sender = senderID.flatMap(MailboxParser.principalID).map { " sender=\($0)" }
    return "## \(time) [\(from) \(arrow) \(to): \(tag)] \(subject)\n"
      + "Mail-Id: \(mailID) route=\(route)\(sender ?? "")\n\n\(body)\n"
  }
}

public enum HeaderTime {
  /// `yyyy-MM-dd HH:mm` in the given zone, from the injected clock's date.
  public static func string(from date: Date, timeZone: TimeZone) -> String {
    date.formatted(
      Date.VerbatimFormatStyle(
        format:
          "\(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
        locale: Locale(identifier: "en_US_POSIX"), timeZone: timeZone,
        calendar: Calendar(identifier: .gregorian)))
  }
}
