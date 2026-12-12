import AgentMailApplication
import AgentMailDomain
import Foundation

/// `<dir>/<mail-id>.json`, one atomic 0600 file per send.
public struct JSONOutbox: Outbox {
  public struct Failure: Error, CustomStringConvertible {
    public let description: String
  }

  private struct Document: Codable {
    let v: Int
    let mailID: String
    let to: String
    let tag: String
    let subject: String
    let body: String
    let route: String
    let results: [String: String]
    let createdMs: Int64

    enum CodingKeys: String, CodingKey {
      case v, to, tag, subject, body, route, results
      case mailID = "mail_id"
      case createdMs = "created_ms"
    }
  }

  private let directory: String

  public init(directory: String) {
    self.directory = directory
  }

  public func save(_ record: OutboxRecord) throws {
    let document = Document(
      v: 1, mailID: record.mailID, to: record.to, tag: record.tag, subject: record.subject,
      body: record.body, route: record.route.rawValue,
      results: record.results.mapValues(\.rawValue), createdMs: record.createdMs)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    try AtomicFile.replace(path: try path(for: record.mailID), with: try encoder.encode(document))
  }

  public func load(mailID: String) throws -> OutboxRecord? {
    let file = try path(for: mailID)
    guard try NoFollow.exists(file) else { return nil }
    let document = try JSONDecoder().decode(
      Document.self, from: NoFollow.readData(file))
    guard document.v == 1 else { throw Failure(description: "\(file): version \(document.v)") }
    guard let route = Mode(parsing: document.route) else {
      throw Failure(description: "\(file): unknown route \(document.route)")
    }
    var results: [String: OutboxRecord.State] = [:]
    for (channel, state) in document.results {
      guard let parsed = OutboxRecord.State(rawValue: state) else {
        throw Failure(description: "\(file): unknown state \(state)")
      }
      results[channel] = parsed
    }
    return OutboxRecord(
      mailID: document.mailID, to: document.to, tag: document.tag, subject: document.subject,
      body: document.body, route: route, results: results, createdMs: document.createdMs)
  }

  /// The Mail-Id becomes a file name, so only a lower-case UUID is accepted.
  private func path(for mailID: String) throws -> String {
    guard let _ = UUID(uuidString: mailID), mailID == mailID.lowercased() else {
      throw Failure(description: "mail id is not a lower-case UUID: \(mailID)")
    }
    return "\(directory)/\(mailID).json"
  }
}
