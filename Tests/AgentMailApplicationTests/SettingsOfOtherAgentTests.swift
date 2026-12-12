import AgentMailApplication
import AgentMailDomain
import Foundation
import Testing

private struct PrintingScript: SettingsScript {
  let output: Result<Data, any Error>
  func run(agent: String) async throws -> Data { try output.get() }
}

private final class HeldCache: ChannelCache, @unchecked Sendable {
  var data: Data?
  init(_ data: Data? = nil) { self.data = data }
  func loadLastGood() throws -> Data? { data }
  func store(_ document: Data) throws { data = document }
  func confirmUnchanged() throws {}
}

private struct NoRecords: EventLog {
  func record(_ event: Event) {}
}

private struct ScriptDown: Error {}

/// A document that names one agent is never the settings of another.
@Suite struct SettingsOfOtherAgentTests {
  private let ofAlice = Data(
    """
    {"version":1,"agent":"alice","family":"f","mode":"file","state_dir":"/tmp/s",\
    "file":{"format":"markdown-headers","mailbox":"/tmp/m.md","role":"ALPHA",\
    "seen":"/tmp/a.seen","lock":"/tmp/m.lock"},"peers":[]}
    """.utf8)

  @Test func aScriptThatPrintsAnotherAgentIsRejectedAndNotCached() async {
    let cache = HeldCache()
    let resolution = await SettingsResolver(
      script: PrintingScript(output: .success(ofAlice)), cache: cache, events: NoRecords()
    ).resolve(agent: "bob")

    #expect(resolution.settings == nil, "bob has no settings")
    #expect(resolution.fallbackReason?.contains("alice") == true, "the other agent is named")
    #expect(cache.data == nil, "and nothing is cached for bob")
  }

  @Test func aCacheOfAnotherAgentIsNotUsed() async {
    let resolution = await SettingsResolver(
      script: PrintingScript(output: .failure(ScriptDown())), cache: HeldCache(ofAlice),
      events: NoRecords()
    ).resolve(agent: "bob")

    #expect(resolution.settings == nil, "bob gets none of alice's channels")
    #expect(resolution.source == .none, "there is no source")
  }
}
