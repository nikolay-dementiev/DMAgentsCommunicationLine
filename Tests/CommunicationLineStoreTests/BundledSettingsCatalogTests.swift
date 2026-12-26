import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStore
import Foundation
import Testing

@Suite struct BundledSettingsCatalogTests {
  @Test func test_shippedCatalog_holdsTheShippedKeysWithTheSpecifiedDefaults() throws {
    let catalog = try BundledSettingsCatalogSource.shipped.load()
    let defaults = Dictionary(
      uniqueKeysWithValues: catalog.definitions.map { ($0.key, $0.defaultValue) })

    #expect(
      defaults == [
        "store.busy_timeout": .integer(5000),
        "retention.messages.live": .integer(90),
        "retention.activity.live": .integer(90),
        "retention.activity.max_rows": .integer(1_000_000),
        "limits.activity.refusal_window": .integer(60),
        "cleanup.interval": .integer(300),
        "storage.budget": .integer(5_000_000_000),
        "storage.warning_percent": .integer(80),
        "storage.refusal_percent": .integer(95),
        "health.threshold": .integer(1800),
        "messaging.wait": .integer(900),
        "messaging.wait_recheck": .integer(5),
        "messaging.subject_max": .integer(512),
        "messaging.body_max": .integer(262_144),
        "messaging.page_size": .integer(100),
        "wire.recipients": .integer(32),
        "quota.messages.assigned_per_principal": .integer(100_000),
        "limits.waits.global": .integer(128),
        "limits.waits.principal": .integer(2),
        "limits.followers.global": .integer(16),
        "limits.followers.principal": .integer(2),
        "limits.connections": .integer(256),
        "limits.connections.owner_reserve": .integer(8),
        "service.request_deadline": .integer(10),
        "service.frame_max": .integer(2_097_152),
        "limits.starts.warm.principal": .integer(6),
        "limits.starts.warm.global": .integer(20),
        "limits.starts.cold.principal": .integer(1),
        "limits.starts.cold.global": .integer(3),
        "limits.starts.pair": .integer(12),
        "limits.starts.root": .integer(6),
        "limits.starts.depth": .integer(3),
        "limits.starts.budget.short": .integer(1500),
        "limits.starts.budget.week": .integer(8000),
        "starts.price.warm": .integer(50),
        "starts.price.cold": .integer(300),
        "starts.warm_window": .integer(3300),
      ], "the shipped keys and defaults")
  }

  @Test func test_shippedCatalog_rangesFollowTheSpecification() throws {
    let catalog = try BundledSettingsCatalogSource.shipped.load()

    #expect(
      catalog.definition(for: "storage.warning_percent")?.range
        == SettingRange(minimum: 1, maximum: 98), "warning percent is 1..98")
    #expect(
      catalog.definition(for: "health.threshold")?.range
        == SettingRange(minimum: 60, maximum: 86400), "threshold is 60..86400")
    #expect(
      catalog.definition(for: "messaging.wait")?.range
        == SettingRange(minimum: 0, maximum: 900), "wait is 0..900")
    #expect(
      catalog.definition(for: "messaging.page_size")?.range
        == SettingRange(minimum: 1, maximum: 100), "page size is 1..100")
    #expect(
      catalog.definition(for: "messaging.subject_max")?.range
        == SettingRange(minimum: 1, maximum: 512), "subject limit is capped at 512")
    #expect(
      catalog.definition(for: "messaging.body_max")?.range
        == SettingRange(minimum: 1, maximum: 262_144), "body limit is capped at 262144")
    #expect(
      catalog.definition(for: "service.frame_max")?.range
        == SettingRange(minimum: 4096, maximum: 16_777_216), "frame limit is 4096..16777216")
    #expect(
      catalog.definition(for: "wire.recipients")?.defaultValue == .integer(32),
      "recipients per message default to 32")
    #expect(
      catalog.definition(for: "quota.messages.assigned_per_principal")?.defaultValue
        == .integer(100_000), "pending deliveries per recipient default to 100000")
    #expect(
      catalog.definition(for: "retention.activity.live")?.range
        == SettingRange(minimum: 1, maximum: 3650), "activity retention is 1..3650 days")
    #expect(
      catalog.definition(for: "cleanup.interval")?.range
        == SettingRange(minimum: 1, maximum: 300), "the cleanup interval is 1..300 seconds")
    #expect(
      catalog.definition(for: "health.threshold")?.scopes == [.global, .family, .principal],
      "the overdue threshold is settable per family and per principal")
  }

  @Test func test_load_missingResource_isReported() {
    let source = BundledSettingsCatalogSource(bundle: .main, resourceName: "no-such-defaults")

    #expect(throws: StoreError.missingResource("no-such-defaults.json")) {
      _ = try source.load()
    }
  }
}
