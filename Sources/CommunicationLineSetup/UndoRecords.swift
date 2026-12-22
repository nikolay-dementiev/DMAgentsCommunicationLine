import CommunicationLineInstall
import Foundation

/// The records of the runs of a home. Undo never guesses which one is meant.
public enum UndoRecords {
  /// The kept copy of the plan of a record: of the one named, or of the only one. Nil when there
  /// is none.
  public static func planCopy(_ journal: String?, home: URL) throws -> String? {
    let folder = ApplyJournal.url("x", home: home).deletingLastPathComponent()
    let record: URL
    if let journal {
      record = URL(fileURLWithPath: journal).standardizedFileURL
      guard record.deletingLastPathComponent().path == folder.standardizedFileURL.path else {
        throw ApplyRefused(
          code: "another_home", reason: "\(journal) is not a record of this home; give --home")
      }
    } else {
      let found = try records(in: folder)
      guard found.count < 2 else {
        let list = found.map { describe($0) }.joined(separator: "; ")
        throw ApplyRefused(
          code: "several_records", reason: "name one with --journal or --plan: \(list)")
      }
      guard let only = found.first else { return nil }
      record = only
    }
    let copy = record.deletingPathExtension().appendingPathExtension("plan.json")
    guard FileManager.default.fileExists(atPath: copy.path) else {
      throw ApplyRefused(
        code: "no_plan_copy",
        reason: "\(record.path) has no copy of its plan beside it; give the plan file with --plan")
    }
    return copy.path
  }

  private static func records(in folder: URL) throws -> [URL] {
    guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(atPath: folder.path)
      .filter { $0.range(of: #"^[0-9a-f]{64}\.jsonl$"#, options: .regularExpression) != nil }
      .sorted().map { folder.appendingPathComponent($0) }
  }

  /// The date of the record and the groups of its plan.
  private static func describe(_ record: URL) -> String {
    let copy = record.deletingPathExtension().appendingPathExtension("plan.json")
    var groups = "groups unknown"
    do {
      let saved = try SavedPlan(try Data(contentsOf: copy))
      groups = try SetupAnswers.parse(saved.answers).groups.map(\.name).joined(separator: ", ")
    } catch {
      groups = "its plan cannot be read"
    }
    let modified: Date?
    do {
      modified =
        try FileManager.default.attributesOfItem(atPath: record.path)[.modificationDate]
        as? Date
    } catch {
      modified = nil
    }
    let day = modified.map { $0.formatted(.iso8601.year().month().day()) } ?? "date unknown"
    return "\(record.path) (\(day), \(groups))"
  }
}
