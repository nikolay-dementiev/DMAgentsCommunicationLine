import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStore
import CommunicationLineSystem
import CommunicationLineWire
import Foundation

/// The wall clock of the running service.
struct SystemWallClock: WallClock {
  func now() -> Date { Date() }
}

public enum ServiceRuntimeError: Error, Equatable {
  case missingSetting(String)
  case invalidFrameMaximum(Int64)
}

extension StopFile: StartStopReading {
  public func isStopped() -> Bool { isPresent() }
}

/// The composition root: the one place that picks the concrete store, services and arrival.
public final class ServiceRuntime {
  /// File names inside the store folder.
  public static let databaseName = ServiceFiles.databaseName

  public let dispatcher: RequestDispatcher
  /// The largest frame the service reads or writes, from the `service.frame_max` setting at start.
  public let frameMaximum: Int
  /// How often the service runs cleanup, from the `cleanup.interval` setting at start.
  public let cleanupInterval: TimeInterval
  public let cleanup: CleanupRunner
  /// The most connections open at once, from `limits.connections` at start.
  public let connectionLimit: Int
  /// The connections kept for the owner, from `limits.connections.owner_reserve` at start.
  public let ownerReserve: Int
  /// How long a client has to send its request, from `service.request_deadline` at start.
  public let requestDeadline: TimeInterval
  private let store: SQLiteStore
  private let arrival: InProcessMailArrival
  private let changes: InProcessChangeSignal

  private init(
    dispatcher: RequestDispatcher, frameMaximum: Int, cleanupInterval: TimeInterval,
    cleanup: CleanupRunner, connectionLimit: Int, ownerReserve: Int,
    requestDeadline: TimeInterval, store: SQLiteStore, arrival: InProcessMailArrival,
    changes: InProcessChangeSignal
  ) {
    self.changes = changes
    self.connectionLimit = connectionLimit
    self.ownerReserve = ownerReserve
    self.requestDeadline = requestDeadline
    self.cleanupInterval = cleanupInterval
    self.cleanup = cleanup
    self.arrival = arrival
    self.dispatcher = dispatcher
    self.frameMaximum = frameMaximum
    self.store = store
  }

  /// Opens (or creates) the store in `storeFolder` and wires the services onto it.
  public static func open(
    storeFolder: URL, clock: (any WallClock)? = nil,
    reporter: any FailureReporter = StandardErrorReporter(),
    processes: any ProcessInspecting = SystemProcessInspector(),
    elapsed: (any ElapsedTimeSource)? = nil
  ) throws -> ServiceRuntime {
    let catalog = try BundledSettingsCatalogSource.shipped.load()
    let busyTimeout = try integerDefault(of: "store.busy_timeout", in: catalog)
    let store = try SQLiteStore.open(
      at: storeFolder.appendingPathComponent(databaseName),
      busyTimeoutMilliseconds: Int(busyTimeout), migrations: SchemaMigrations.all)
    let clock: any WallClock = clock ?? SystemWallClock()
    let identity = IdentityService(
      store: SQLiteIdentityStore(store: store), random: SecureRandomSource(),
      identifiers: UUIDIdentifierSource(), clock: clock)
    let rights = RightsService(
      rights: SQLiteRightsStore(store: store), principals: SQLiteIdentityStore(store: store),
      authenticator: identity, clock: clock)
    let settingsStore = SQLiteSettingsStore(store: store)
    let settings = SettingsService(
      catalog: catalog, store: settingsStore, clock: clock, authenticator: identity)
    let arrival = InProcessMailArrival()
    let waitQuota = WaitQuota()
    let changes = InProcessChangeSignal()
    let followers = FollowRegistry(clock: clock)
    let listening = MergedListeningRegistry([waitQuota, followers])
    let storage = StorageService(store: SQLiteStorageStore(store: store), settings: settings)
    let messages = MessageService(
      store: SignallingMessageStore(
        base: SQLiteMessageStore(store: store, processes: processes), changes: changes),
      rights: SQLiteRightsStore(store: store),
      authenticator: identity, settings: settings, identifiers: UUIDIdentifierSource(),
      clock: clock, arrival: arrival,
      waitLimiter: waitQuota, storage: storage)
    try applyStoredBusyTimeout(catalog: catalog, settings: settingsStore, to: store)
    let frameMaximum = try frameMaximum(catalog: catalog, store: settingsStore)
    let activity = ActivityService(
      store: SQLiteActivityStore(store: store), identity: identity, settings: settings,
      clock: clock)
    let transactions = SQLiteTransactionRunner(store: store)
    let startClock = SteadyClock(wall: clock, elapsed: elapsed ?? ContinuousElapsedTime())
    let cleanup = CleanupRunner(
      service: CleanupService(
        store: SQLiteRetentionStore(store: store), settings: settings, transactions: transactions,
        clock: clock, startClock: startClock),
      clock: clock)
    let ledger = SQLiteStartLedger(store: store)
    let endings = StartEndingService(
      ledger: ledger, processes: processes, authenticator: identity, clock: clock)
    let presence = PresenceService(
      store: SQLitePresenceStore(store: store), authenticator: identity, processes: processes,
      userID: UInt32(geteuid()), clock: clock, observer: endings, transactions: transactions)
    let directory = DirectoryService(
      store: SQLiteDirectoryStore(store: store), identity: identity, listening: listening,
      sessions: presence)
    let health = HealthService(
      store: SQLiteHealthStore(store: store), settings: settings,
      storage: storage,
      cleanup: cleanup, identity: identity, directory: directory, listening: listening,
      clock: clock, startedAt: clock.now())
    let starts = StartAdmissionService(
      ledger: ledger, presence: SQLitePresenceStore(store: store),
      principals: SQLiteIdentityStore(store: store), processes: processes, waits: waitQuota,
      authenticator: identity, settings: settings,
      clock: startClock, wall: clock,
      stop: StopFile(storeFolder: storeFolder))
    let dispatcher = RequestDispatcher(
      identity: identity, rights: rights, settings: settings, messages: messages,
      activity: activity, cleanup: cleanup, health: health, directory: directory,
      caller: CallerService(
        identity: identity, rights: rights, directory: SQLiteDirectoryStore(store: store),
        listening: listening),
      presence: presence,
      follow: EventFollowService(
        events: EventService(
          store: SQLiteEventStore(store: store), rights: SQLiteRightsStore(store: store),
          authenticator: identity, clock: clock, frameBytes: frameMaximum),
        changes: changes, leases: followers, settings: settings, authenticator: identity,
        clock: clock),
      startRules: StartRuleService(
        rules: SQLiteStartRuleStore(store: store), principals: SQLiteIdentityStore(store: store),
        authenticator: identity, settings: settings, clock: clock),
      starts: starts, endings: endings,
      startList: StartListService(
        history: SQLiteStartHistory(store: store), authenticator: identity, settings: settings),
      frameMaximum: frameMaximum, transactions: transactions, reporter: reporter)
    return ServiceRuntime(
      dispatcher: dispatcher, frameMaximum: frameMaximum,
      cleanupInterval: try positiveSeconds("cleanup.interval", settings), cleanup: cleanup,
      connectionLimit: Int(try positiveSeconds("limits.connections", settings)),
      ownerReserve: try nonNegativeInteger("limits.connections.owner_reserve", settings),
      requestDeadline: try positiveSeconds("service.request_deadline", settings), store: store,
      arrival: arrival, changes: changes)
  }

  /// Answers every parked `wait` now, as if its time had run out.
  public func cancelWaits() {
    arrival.close()
    changes.close()
  }

  /// Blocks until at least `count` waits are parked; false when `limit` passes first. A parked
  /// wait already holds its place, so it shows as listening.
  package func waitForParkedWaits(_ count: Int, upTo limit: TimeInterval) -> Bool {
    arrival.waitForPark(upTo: limit) { $0 >= count }
  }

  /// Closes the database. The dispatcher answers `internal` to anything that arrives later.
  public func close() {
    store.close()
  }

  /// A catalog integer that must be at least one, as a number.
  private static func positiveSeconds(_ key: String, _ settings: SettingsService) throws
    -> TimeInterval
  {
    guard case .integer(let value) = try settings.serviceValue(of: key), value >= 1 else {
      throw ServiceRuntimeError.missingSetting(key)
    }
    return TimeInterval(value)
  }

  /// A catalog integer that may be zero, as a number.
  private static func nonNegativeInteger(_ key: String, _ settings: SettingsService) throws -> Int {
    guard case .integer(let value) = try settings.serviceValue(of: key), value >= 0,
      let number = Int(exactly: value)
    else { throw ServiceRuntimeError.missingSetting(key) }
    return number
  }

  private static func integerDefault(of key: String, in catalog: SettingsCatalog) throws -> Int64 {
    guard case .integer(let value)? = catalog.definition(for: key)?.defaultValue else {
      throw ServiceRuntimeError.missingSetting(key)
    }
    return value
  }

  /// The store opens with the catalog default, because the stored value lives inside it; once it is
  /// open, an override of `store.busy_timeout` replaces the default for every later operation.
  private static func applyStoredBusyTimeout(
    catalog: SettingsCatalog, settings: any SettingsStore, to store: SQLiteStore
  ) throws {
    let key = "store.busy_timeout"
    guard let definition = catalog.definition(for: key) else {
      throw ServiceRuntimeError.missingSetting(key)
    }
    let stored = try settings.storedValues(key: key, family: nil, principal: nil)
    let value = definition.effectiveValue(principal: nil, family: nil, global: stored.global)
    guard case .integer(let milliseconds) = value, milliseconds >= 0 else {
      throw ServiceRuntimeError.missingSetting(key)
    }
    try store.setBusyTimeout(milliseconds: Int(milliseconds))
  }

  public var busyTimeoutMilliseconds: Int { store.busyTimeoutMilliseconds }

  private static func frameMaximum(catalog: SettingsCatalog, store: any SettingsStore) throws -> Int
  {
    let key = "service.frame_max"
    guard let definition = catalog.definition(for: key) else {
      throw ServiceRuntimeError.missingSetting(key)
    }
    let stored = try store.storedValues(key: key, family: nil, principal: nil)
    let value = definition.effectiveValue(principal: nil, family: nil, global: stored.global)
    guard case .integer(let bytes) = value, bytes >= 1, bytes <= Int64(Int32.max) else {
      throw ServiceRuntimeError.invalidFrameMaximum(
        { if case .integer(let raw) = value { return raw } else { return 0 } }())
    }
    return Int(bytes)
  }
}
