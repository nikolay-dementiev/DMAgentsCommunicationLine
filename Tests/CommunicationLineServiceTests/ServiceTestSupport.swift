import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineService
import CommunicationLineSystem
import CommunicationLineWire
import Foundation
import SQLite3

/// A service runtime on a real store in a short folder under /tmp: a socket path is limited to about
/// a hundred bytes, which the usual per-test temporary folders exceed.
final class ServiceFixture: @unchecked Sendable {
  let folder: URL
  let runtime: ServiceRuntime

  let clock: TestClock

  init(
    clock: TestClock = TestClock(), reporter: any FailureReporter = StandardErrorReporter(),
    processes: any ProcessInspecting = SystemProcessInspector(),
    elapsed: (any ElapsedTimeSource)? = nil
  ) throws {
    let name = "cl-" + UUID().uuidString.prefix(8).lowercased()
    folder = URL(fileURLWithPath: "/tmp/\(name)", isDirectory: true)
    self.clock = clock
    runtime = try ServiceRuntime.open(
      storeFolder: folder, clock: clock, reporter: reporter, processes: processes,
      elapsed: elapsed ?? ClockElapsedTime(clock))
  }

  deinit {
    try? FileManager.default.removeItem(at: folder)
  }

  func call(_ operation: String, token: String? = nil, _ arguments: [String: WireValue] = [:])
    -> WireResponse
  {
    runtime.dispatcher.handle(
      WireRequest(token: token, operation: operation, arguments: arguments))
  }

  /// The owner token of a fresh store.
  func bootstrapOwner() throws -> String {
    try string(call("owner.credential"), "token")
  }

  /// Creates a principal and issues its credential; returns its id and token.
  func enrol(owner: String, family: String, name: String, role: String? = "agent") throws
    -> (id: String, token: String)
  {
    var arguments = ["family": WireValue.string(family), "name": .string(name)]
    if let role { arguments["role"] = .string(role) }
    let created = call("principal.create", token: owner, arguments)
    let id = try string(created, "id")
    let issued = call("credential.issue", token: owner, ["principal": .string(id)])
    return (id, try string(issued, "token"))
  }

  func string(_ response: WireResponse, _ key: String) throws -> String {
    guard case .object(let fields)? = response.result, case .string(let value)? = fields[key]
    else { throw FixtureError.missing(key, response) }
    return value
  }

  func field(_ response: WireResponse, _ key: String) throws -> WireValue {
    guard case .object(let fields)? = response.result, let value = fields[key] else {
      throw FixtureError.missing(key, response)
    }
    return value
  }
}

/// The time that passed as the test clock tells it, so that moving the clock moves the windows.
struct ClockElapsedTime: ElapsedTimeSource {
  private let clock: TestClock

  init(_ clock: TestClock) { self.clock = clock }

  func elapsed() -> TimeInterval { clock.now().timeIntervalSince1970 }
}

enum FixtureError: Error {
  case missing(String, WireResponse)
}

/// A clock the test moves by hand.
final class TestClock: WallClock, @unchecked Sendable {
  private let lock = NSLock()
  private var instant: Date

  init(start: Date = Date(timeIntervalSince1970: 1_800_000_000)) { instant = start }

  func now() -> Date {
    lock.lock()
    defer { lock.unlock() }
    return instant
  }

  func advance(seconds: Double) {
    lock.lock()
    instant = instant.addingTimeInterval(seconds)
    lock.unlock()
  }

  func advance(days: Double) {
    lock.lock()
    instant = instant.addingTimeInterval(days * 86_400)
    lock.unlock()
  }
}

/// A second connection to the service's database file, to look at it from outside.
final class RawFile {
  private var handle: OpaquePointer?

  init(folder: URL) throws {
    let path = folder.appendingPathComponent(ServiceRuntime.databaseName).path
    guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
      throw POSIXError(.EIO)
    }
  }

  deinit { sqlite3_close(handle) }

  func execute(_ sql: String) throws {
    guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw POSIXError(.EIO) }
  }

  /// Every column of every activity record, joined into one text.
  func activityDump() throws -> String {
    var statement: OpaquePointer?
    guard
      sqlite3_prepare_v2(
        handle,
        "SELECT actor || '|' || operation || '|' || outcome || '|' || targets FROM activity",
        -1, &statement, nil) == SQLITE_OK
    else { throw POSIXError(.EIO) }
    defer { sqlite3_finalize(statement) }
    var lines: [String] = []
    while sqlite3_step(statement) == SQLITE_ROW {
      lines.append(String(cString: sqlite3_column_text(statement, 0)))
    }
    return lines.joined(separator: "\n")
  }

  /// The first column of the first row, or "" when it is NULL.
  func text(_ sql: String) throws -> String {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
      throw POSIXError(.EIO)
    }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else { throw POSIXError(.EIO) }
    return sqlite3_column_text(statement, 0).map { String(cString: $0) } ?? ""
  }

  /// The number of rows in `table`.
  func count(_ table: String) throws -> Int {
    var statement: OpaquePointer?
    guard
      sqlite3_prepare_v2(handle, "SELECT COUNT(*) FROM \(table)", -1, &statement, nil) == SQLITE_OK
    else { throw POSIXError(.EIO) }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW else { throw POSIXError(.EIO) }
    return Int(sqlite3_column_int64(statement, 0))
  }
}

extension ServiceHost {
  /// Returns once `count` waits are parked: the service itself says so. A parked wait already
  /// shows as listening.
  func waitUntilParked(count: Int) async -> Bool {
    await offPool { self.waitForParkedWaits(count, upTo: hangGuard) }
  }
}
