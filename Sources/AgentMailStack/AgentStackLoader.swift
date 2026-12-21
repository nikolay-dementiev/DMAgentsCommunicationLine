import AgentMailShared
import AgentMailApplication
import AgentMailDomain
import Foundation

/// Finds an agent's settings and builds its channels, the way `agent-mail --as <name>` does. Every
/// program that reads an agent's mail loads it here, so none of them sees another mailbox.
public struct AgentStackLoader: Sendable {
  public struct Request: Sendable {
    public let agent: String
    public let home: String
    /// Nil means the default folder below `home`.
    public let settingsDir: String?
    /// A chosen bootstrap state folder, which may hold several agents. Nil means the agent's own.
    public let stateDir: String?
    /// Written into the event log.
    public let operation: String
    public let scriptTimeout: Duration
    public let channelTimeout: Duration
    /// How many commline inbox pages are enough; nil reads them all.
    public let commlinePageLimit: Int?
    public let strictCursor: Bool

    public init(
      agent: String, home: String, settingsDir: String?, stateDir: String?, operation: String,
      scriptTimeout: Duration, channelTimeout: Duration, commlinePageLimit: Int? = nil,
      strictCursor: Bool = false
    ) {
      self.commlinePageLimit = commlinePageLimit
      self.strictCursor = strictCursor
      self.agent = agent
      self.home = home
      self.settingsDir = settingsDir
      self.stateDir = stateDir
      self.operation = operation
      self.scriptTimeout = scriptTimeout
      self.channelTimeout = channelTimeout
    }
  }

  public struct Loaded: Sendable {
    public let settings: AgentSettings
    public let resolution: SettingsResolution
    public let stack: ChannelStack
    public let events: any EventLog
    public let settingsDir: String
    public let cachePath: String
  }

  public enum Outcome: Sendable {
    case loaded(Loaded)
    case noSettings(reason: String, script: String)
    /// A state folder that must not be read or written.
    case untrustedState(String)
  }

  private let runner: any ProcessRunner
  private let complain: @Sendable (String) -> Void

  public init(runner: any ProcessRunner, complain: @escaping @Sendable (String) -> Void) {
    self.runner = runner
    self.complain = complain
  }

  public func load(_ request: Request) async -> Outcome {
    let settingsDir = request.settingsDir ?? "\(request.home)/.config/agent-mail"
    let bootstrap = request.stateDir ?? "\(request.home)/.local/state/agent-mail/\(request.agent)"
    // The default state folder belongs to one agent; a folder that was chosen may hold several.
    let cacheName =
      request.stateDir == nil ? "channels.cache.json" : "channels.\(request.agent).cache.json"
    let cache = "\(bootstrap)/\(cacheName)"
    let bootstrapEvents = events(in: bootstrap, request.operation)
    let resolver = SettingsResolver(
      script: ScriptSettingsSource(
        directory: settingsDir, runner: runner, timeout: request.scriptTimeout),
      cache: JSONFileChannelCache(path: cache), events: bootstrapEvents)
    // The resolver writes its events and cache into this folder, making it if need be, so it is
    // checked first. A path that cannot hold a folder takes no write and is reported by the event
    // log.
    var bootstrapInfo = stat()
    if lstat(bootstrap, &bootstrapInfo) == 0 || errno == ENOENT,
      let refusal = Self.refusal(ofStateFolder: bootstrap)
    {
      return .untrustedState(refusal)
    }
    let resolution = await resolver.resolve(agent: request.agent)
    guard let settings = resolution.settings else {
      return .noSettings(
        reason: resolution.fallbackReason ?? "no settings",
        script: "\(settingsDir)/agents_settings_\(request.agent).sh")
    }
    if let refusal = Self.refusal(ofStateFolder: settings.stateDir) {
      return .untrustedState(refusal)
    }
    let log = events(in: settings.stateDir, request.operation)
    if settings.stateDir != bootstrap {
      log.record(
        Event(kind: "settings_fallback", detail: "state_dir differs from the bootstrap folder"))
    }
    let stack = ChannelSetBuilder(
      runner: runner, timeout: request.channelTimeout,
      commlinePageLimit: request.commlinePageLimit, strictCursor: request.strictCursor,
      complain: complain
    ).build(
      settings: settings, events: log,
      routeOverride: resolution.source == .script ? nil : .file)
    return .loaded(
      Loaded(
        settings: settings, resolution: resolution, stack: stack, events: log,
        settingsDir: settingsDir, cachePath: cache))
  }

  /// Why the state folder cannot hold an agent's ledger, outbox and locks: it must be a real
  /// folder of the caller that nobody else can write. A missing one is made later, private.
  public static func refusal(ofStateFolder path: String) -> String? {
    var path = path
    while path.count > 1, path.hasSuffix("/") { path.removeLast() }
    var info = stat()
    do {
      if lstat(path, &info) != 0, errno == ENOENT {
        // Nothing to check yet but the folders it will be made in.
        try FileTrust.checkFolders(above: path, of: "state folder \(path)", callerID: getuid())
        return nil
      }
      try FileTrust.check(path: path, kind: .directory, label: "state folder", callerID: getuid())
      return nil
    } catch {
      return "\(error); nothing was read or written there"
    }
  }

  private func events(in folder: String, _ operation: String) -> JSONLEventLog {
    JSONLEventLog(path: "\(folder)/events.jsonl", op: operation, complain: complain)
  }
}
