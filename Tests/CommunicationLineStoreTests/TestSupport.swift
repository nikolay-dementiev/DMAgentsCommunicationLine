import Foundation
import SQLite3
import Testing

/// A scratch folder that is removed when the value goes out of scope.
final class TemporaryDirectory {
  let url: URL

  init() throws {
    let location = FileManager.default.temporaryDirectory
      .appending(path: "communicationline-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
    url = location
  }

  deinit {
    do {
      try FileManager.default.removeItem(at: url)
    } catch {
      Issue.record("could not remove scratch folder \(url.path): \(error)")
    }
  }

  /// A path inside the scratch folder whose parent folder does not exist yet.
  var storePath: URL {
    url.appending(path: "store", directoryHint: .isDirectory)
      .appending(path: "communicationline.sqlite", directoryHint: .notDirectory)
  }
}

/// A second, independent connection used to observe a database file from outside the store.
final class RawDatabase {
  private var handle: OpaquePointer?

  init(path: URL) throws {
    guard sqlite3_open_v2(path.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
      throw RawDatabaseError.open(String(cString: sqlite3_errmsg(handle)))
    }
  }

  deinit { sqlite3_close(handle) }

  func execute(_ sql: String) throws {
    guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
      throw RawDatabaseError.statement(String(cString: sqlite3_errmsg(handle)))
    }
  }

  func integer(_ sql: String) throws -> Int {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
      throw RawDatabaseError.statement(String(cString: sqlite3_errmsg(handle)))
    }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else { throw RawDatabaseError.noRow }
    return Int(sqlite3_column_int64(statement, 0))
  }

  /// The first column of the first row, or "" when it is NULL.
  func text(_ sql: String) throws -> String {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
      throw RawDatabaseError.statement(String(cString: sqlite3_errmsg(handle)))
    }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else { throw RawDatabaseError.noRow }
    return sqlite3_column_text(statement, 0).map { String(cString: $0) } ?? ""
  }

  /// The steps SQLite takes for `sql`, its parameters unbound.
  func plan(of sql: String) throws -> String {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(handle, "EXPLAIN QUERY PLAN " + sql, -1, &statement, nil) == SQLITE_OK
    else { throw RawDatabaseError.statement(String(cString: sqlite3_errmsg(handle))) }
    defer { sqlite3_finalize(statement) }
    var steps: [String] = []
    while sqlite3_step(statement) == SQLITE_ROW {
      steps.append(sqlite3_column_text(statement, 3).map { String(cString: $0) } ?? "")
    }
    return steps.joined(separator: "; ")
  }

  func tableExists(_ name: String) throws -> Bool {
    try integer("SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = '\(name)'") == 1
  }
}

enum RawDatabaseError: Error {
  case open(String)
  case statement(String)
  case noRow
}
