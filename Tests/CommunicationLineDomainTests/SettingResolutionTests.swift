import CommunicationLineDomain
import Testing

@Suite struct SettingResolutionTests {
  private func limit(scopes: String = #"["global","family","principal"]"#) throws
    -> SettingDefinition
  {
    let catalog = try SettingsCatalog.decode(from: catalogData(integerSetting(scopes: scopes)))
    return try #require(catalog.definitions.first)
  }

  @Test func test_effectiveValue_principalBeatsFamilyBeatsGlobalBeatsDefault() throws {
    let definition = try limit()

    #expect(
      definition.effectiveValue(principal: .integer(1), family: .integer(2), global: .integer(3))
        == .integer(1), "principal wins")
    #expect(
      definition.effectiveValue(principal: nil, family: .integer(2), global: .integer(3))
        == .integer(2), "family wins when there is no principal value")
    #expect(
      definition.effectiveValue(principal: nil, family: nil, global: .integer(3)) == .integer(3),
      "global wins when there is no narrower value")
    #expect(
      definition.effectiveValue(principal: nil, family: nil, global: nil) == .integer(5),
      "the default applies when nothing is set")
  }

  @Test func test_effectiveValue_ignoresScopesTheKeyDoesNotAllow() throws {
    let definition = try limit(scopes: #"["global"]"#)

    #expect(
      definition.effectiveValue(principal: .integer(1), family: .integer(2), global: .integer(3))
        == .integer(3), "a stored principal or family value is ignored for a global-only key")
  }
}

@Suite struct SettingSourceTests {
  private func limit(scopes: String = #"["global","family","principal"]"#) throws
    -> SettingDefinition
  {
    let catalog = try SettingsCatalog.decode(from: catalogData(integerSetting(scopes: scopes)))
    return try #require(catalog.definitions.first)
  }

  @Test func test_resolve_namesTheScopeTheValueCameFrom() throws {
    let definition = try limit()

    let principal = definition.resolve(
      principal: .integer(1), family: .integer(2), global: .integer(3))
    let family = definition.resolve(principal: nil, family: .integer(2), global: .integer(3))
    let global = definition.resolve(principal: nil, family: nil, global: .integer(3))
    let fallback = definition.resolve(principal: nil, family: nil, global: nil)

    #expect(principal == ResolvedSetting(value: .integer(1), source: .principal), "principal row")
    #expect(family == ResolvedSetting(value: .integer(2), source: .family), "family row")
    #expect(global == ResolvedSetting(value: .integer(3), source: .global), "global row")
    #expect(fallback == ResolvedSetting(value: .integer(5), source: .default), "the default")
  }

  @Test func test_resolve_ignoresScopesTheKeyDoesNotAllow_andSaysGlobal() throws {
    let definition = try limit(scopes: #"["global"]"#)

    let resolved = definition.resolve(
      principal: .integer(1), family: .integer(2), global: .integer(3))

    #expect(resolved == ResolvedSetting(value: .integer(3), source: .global), "only global counts")
  }

  @Test func test_effectiveValue_isTheValueOfResolve() throws {
    let definition = try limit()

    let cases: [(SettingValue?, SettingValue?, SettingValue?)] = [
      (.integer(1), .integer(2), .integer(3)), (nil, .integer(2), .integer(3)),
      (nil, nil, .integer(3)), (nil, nil, nil),
    ]
    for (principal, family, global) in cases {
      #expect(
        definition.effectiveValue(principal: principal, family: family, global: global)
          == definition.resolve(principal: principal, family: family, global: global).value,
        "effectiveValue and resolve agree")
    }
  }
}
