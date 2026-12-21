import Foundation

/// Says whether each mailbox file has the headers the mail programs read. No entry text is kept.
struct MailboxReader {
  private static let limit = 8 << 20
  /// A longer header is not matched: the pattern's cost grows with the square of the line.
  private static let headerLimit = 4096

  let files: any FileProbe
  /// The store of commline, where the token files are. Nothing in it is opened.
  let store: String

  func read(
    named paths: [String], agents: [MailAgentFinding], notes: inout Notes
  ) -> [MailboxFinding] {
    let all = Set(paths + agents.compactMap(\.mailbox))
    return all.sorted().map { path in
      mailbox(
        path, named: paths.contains(path),
        agents: agents.filter { $0.mailbox.map(FileKey.of) == FileKey.of(path) }.map(\.name),
        notes: &notes)
    }
  }

  private func mailbox(
    _ path: String, named: Bool, agents: [String], notes: inout Notes
  ) -> MailboxFinding {
    func unsupported(_ reason: String) -> MailboxFinding {
      MailboxFinding(
        path: path, format: .unsupported, reason: reason, addresses: [], entries: 0, agents: agents)
    }
    let standard = URL(fileURLWithPath: path).standardizedFileURL.path
    if standard.hasPrefix(store + "/") { return unsupported("is in the store of commline") }
    // The person names a file on purpose; the master is only data.
    if !named && !path.lowercased().hasSuffix(".md") {
      return unsupported("is not a Markdown file, so it is not opened")
    }
    let data: Data
    switch files.kind(of: path) {
    case .absent: return unsupported("does not exist")
    case .link: return unsupported("is a link, which is not followed")
    default:
      do {
        data = try files.contents(of: path, limit: Self.limit)
      } catch {
        notes.add(path, "\(error)")
        return unsupported("\(error)")
      }
    }
    guard let text = String(bytes: data, encoding: .utf8) else {
      return unsupported("is not UTF-8 text")
    }
    // The pattern of the mail programs; this module may not depend on their parser.
    let header = #/## \d{4}-\d{2}-\d{2} \d{2}:\d{2} \[(.+?) (?:->|→) ([^:\]]+?): (.+?)\] ?(.*)/#
    var entries = 0
    var parsed = 0
    var addresses: Set<String> = []
    for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("## ") {
      entries += 1
      guard line.utf8.count <= Self.headerLimit, let match = String(line).wholeMatch(of: header)
      else { continue }
      parsed += 1
      addresses.formUnion([String(match.1), String(match.2)])
    }
    guard parsed > 0 else { return unsupported("has no mail header") }
    return MailboxFinding(
      path: path, format: parsed == entries ? .supported : .supportedWithUnparsed, reason: nil,
      addresses: addresses.sorted(), entries: entries, agents: agents)
  }
}
