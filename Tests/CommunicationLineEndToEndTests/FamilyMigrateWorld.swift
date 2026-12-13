import CommunicationLineInstall
import CommunicationLineWire
import Foundation

/// True for the first caller only, whichever thread it is.
final class Once: @unchecked Sendable {
  private let lock = NSLock()
  private var fired = false

  func first() -> Bool {
    lock.withLock {
      defer { fired = true }
      return !fired
    }
  }
}

/// Counts from one, whichever thread asks.
final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0

  func next() -> Int {
    lock.withLock {
      value += 1
      return value
    }
  }
}

/// A connection that lets a test act between two calls to the service, or answer one itself.
final class InterceptingConnection: ServiceConnection, @unchecked Sendable {
  private let inner: any ServiceConnection
  private let replace: @Sendable (WireRequest) -> WireResponse?
  private let after: @Sendable (WireRequest, WireResponse) -> Void

  init(
    _ inner: any ServiceConnection,
    replace: @escaping @Sendable (WireRequest) -> WireResponse? = { _ in nil },
    after: @escaping @Sendable (WireRequest, WireResponse) -> Void = { _, _ in }
  ) {
    self.inner = inner
    self.replace = replace
    self.after = after
  }

  func exchange(_ request: WireRequest) throws -> WireResponse {
    if let answer = replace(request) { return answer }
    let response = try inner.exchange(request)
    after(request, response)
    return response
  }
}

/// An installed commline in a temporary home, with what the family migration tests need: the
/// owner's token, a plan, and the principals as the service lists them.
final class FamilyMigrateWorld: @unchecked Sendable {
  let installed: InstalledWorld
  let ownerToken: String
  var layout: HostLayout { installed.layout }

  init() async throws {
    installed = try InstalledWorld()
    _ = try await installed.install()
    ownerToken = try String(contentsOf: installed.layout.ownerTokenURL, encoding: .utf8)
      .trimmingCharacters(in: .newlines)
  }

  /// The migration on `layout`, which is this world's own install unless a test names another
  /// one. `wrap` lets a test act between two calls to the service.
  func migration(
    on layout: HostLayout? = nil,
    wrapping wrap: @escaping (any ServiceConnection) -> any ServiceConnection = { $0 }
  ) -> FamilyMigration {
    let target = layout ?? self.layout
    return FamilyMigration(
      layout: target, storeFolder: target.storeFolder,
      manifest: FileManifestListing(manifestURL: target.manifestURL),
      connect: { wrap(SocketServiceConnection(socketPath: $0)) }, stop: NoStopRequests())
  }

  /// A head and two agents of the family `example`; every one has a client unless `clients` is off.
  func plan(clients: Bool = true) throws -> FamilyPlan {
    let client = clients ? ", \"client\": \"claude-code\"" : ""
    let json = """
      {"family": "example", "agents": [
        {"role": "head", "name": "example-head"\(client), "reads_family": true},
        {"role": "agent", "name": "example-builder"\(client)},
        {"role": "agent", "name": "example-reviewer"\(client)}]}
      """
    return try FamilyPlan.parse(Data(json.utf8), file: "plan.json")
  }

  /// The grants as `grant.list` shows them.
  func grants() throws -> [[String: WireValue]] {
    let response = try SocketServiceConnection(socketPath: layout.socketURL.path).exchange(
      WireRequest(token: ownerToken, operation: "grant.list", arguments: [:]))
    guard case .object(let fields)? = response.result, case .array(let items)? = fields["grants"]
    else { throw ProcessError.didNotStart("grant.list answered: \(response)") }
    return items.compactMap { item in
      guard case .object(let entry) = item else { return nil }
      return entry
    }
  }

  func commandFile(_ name: String) -> URL {
    layout.claudeCommandsFolder.appendingPathComponent("commline-\(name).md")
  }

  /// The principals of `family` as `principal.list` shows them.
  func principals(family: String) throws -> [[String: WireValue]] {
    let response = try SocketServiceConnection(socketPath: layout.socketURL.path).exchange(
      WireRequest(
        token: ownerToken, operation: "principal.list", arguments: ["family": .string(family)]))
    // A family with no principal is unknown to the service, which is an empty list here.
    if response.failure?.code == .unknownFamily { return [] }
    guard case .object(let fields)? = response.result,
      case .array(let items)? = fields["principals"]
    else { throw ProcessError.didNotStart("principal.list answered: \(response)") }
    return items.compactMap { item in
      guard case .object(let entry) = item else { return nil }
      return entry
    }
  }
}
