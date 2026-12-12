import AgentMailApplication
import AgentMailDomain
import Foundation
import Testing

private struct FakeScript: SettingsScript {
  let output: Result<Data, any Error>
  func run(agent: String) async throws -> Data { try output.get() }
}

private struct ScriptFailure: Error, CustomStringConvertible {
  let description: String
}

private final class MemoryCache: ChannelCache, @unchecked Sendable {
  var stored: Data?
  var storeCount = 0
  init(_ stored: Data? = nil) { self.stored = stored }
  func loadLastGood() throws -> Data? { stored }
  func confirmUnchanged() throws {}
  func store(_ document: Data) throws {
    stored = document
    storeCount += 1
  }
}

private final class RecordingEvents: EventLog, @unchecked Sendable {
  var events: [Event] = []
  func record(_ event: Event) { events.append(event) }
}

private func document(mode: String = "dual", commline: Bool = true) -> Data {
  var doc: [String: Any] = [
    "version": 1, "agent": "a", "family": "f", "mode": mode, "state_dir": "/tmp/s",
    "file": [
      "format": "markdown-headers", "mailbox": "/tmp/m.md", "role": "ALPHA",
      "seen": "/tmp/h.seen", "lock": "/tmp/m.lock",
    ],
    "peers": [],
  ]
  if commline {
    doc["commline"] = [
      "binary": "/tmp/commline", "store": "/tmp/st", "principal_id": "p", "token_file": "/tmp/t",
    ]
  }
  return (try? JSONSerialization.data(withJSONObject: doc)) ?? Data()
}

@Suite struct SettingsResolverTests {
  private func resolver(
    script: Result<Data, any Error>, cache: MemoryCache, events: RecordingEvents
  ) -> SettingsResolver {
    SettingsResolver(script: FakeScript(output: script), cache: cache, events: events)
  }

  @Test func aGoodScriptIsUsedAndCached() async {
    let cache = MemoryCache()
    let r = await resolver(
      script: .success(document(mode: "commline")), cache: cache, events: .init()
    )
    .resolve(agent: "a")
    #expect(r.source == .script, "the script is the source")
    #expect(r.effectiveMode == .commline, "the script's mode is trusted when the document is valid")
    #expect(r.settings?.configuredChannels == [.file, .commline], "both channels")
    #expect(cache.storeCount == 1, "the good document is cached")
  }

  @Test func anUnchangedDocumentIsNotRewritten() async {
    let doc = document()
    let cache = MemoryCache(doc)
    _ = await resolver(script: .success(doc), cache: cache, events: .init()).resolve(agent: "a")
    #expect(cache.storeCount == 0, "no cache write when the document did not change")
  }

  @Test func everyKindOfBadScriptFallsBackToFileWithTheCachedChannels() async {
    let cached = document(mode: "commline")
    let bad: [(String, Result<Data, any Error>)] = [
      ("script failed", .failure(ScriptFailure(description: "exit 1"))),
      ("malformed", .success(Data("{not json".utf8))),
      ("unknown mode", .success(document(mode: "Commline"))),
      ("empty output", .success(Data())),
    ]
    for (label, output) in bad {
      let events = RecordingEvents()
      let r = await resolver(script: output, cache: MemoryCache(cached), events: events)
        .resolve(agent: "a")
      #expect(r.effectiveMode == .file, "\(label): routes to file, not the cached mode")
      #expect(r.source == .cache, "\(label): channels come from the cache")
      #expect(
        r.settings?.commline != nil, "\(label): the cached commline channel is not dropped")
      #expect(r.fallbackReason?.isEmpty == false, "\(label): a reason is reported")
      #expect(events.events.map(\.kind) == ["settings_fallback"], "\(label): one event recorded")
    }
  }

  @Test func aBadScriptDoesNotOverwriteTheCache() async {
    let cache = MemoryCache(document())
    _ = await resolver(script: .success(document(mode: "nope")), cache: cache, events: .init())
      .resolve(agent: "a")
    #expect(cache.storeCount == 0, "only a fully valid document is cached")
  }

  @Test func noScriptAndNoCacheKnowsNoChannel() async {
    let events = RecordingEvents()
    let r = await resolver(
      script: .failure(ScriptFailure(description: "missing")), cache: MemoryCache(), events: events
    ).resolve(agent: "a")
    #expect(r.source == .none, "nothing is known")
    #expect(r.settings == nil, "no channel list at all")
    #expect(r.effectiveMode == .file, "mode is still file")
    #expect(r.fallbackReason?.contains("missing") == true, "the script's reason is kept")
  }

  @Test func aCorruptCacheIsTreatedAsMissing() async {
    let r = await resolver(
      script: .failure(ScriptFailure(description: "exit 1")), cache: MemoryCache(Data("x".utf8)),
      events: .init()
    ).resolve(agent: "a")
    #expect(r.source == .none, "an unreadable cache is no cache")
  }

  @Test func aCorruptCacheIsRecordedWhenTheScriptFailsToo() async {
    let events = RecordingEvents()
    let cache = MemoryCache(Data("{not json".utf8))
    let r = await resolver(
      script: .failure(ScriptFailure(description: "exit 1")), cache: cache, events: events
    ).resolve(agent: "a")
    #expect(r.settings == nil, "nothing usable")
    #expect(
      events.events.contains { $0.detail.contains("cache") && $0.detail.contains("rejected") },
      "the damaged safety net is recorded: \(events.events.map(\.detail))")
  }
}
