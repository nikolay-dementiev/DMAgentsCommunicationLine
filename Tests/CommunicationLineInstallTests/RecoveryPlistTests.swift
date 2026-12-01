import CommunicationLineDomain
import CommunicationLineInstall
import CommunicationLineWire
import Foundation
import Testing

/// Recovery loads the plist that is on disk, and loading it starts whatever it names. So it goes
/// ahead only when the plist starts this home's service on this home's store.
struct RecoveryPlistTests {
  private typealias World = OwnerRecoveryTests.World

  private static let otherProgram = "/tmp/cli-other/commline-service"
  private static let otherStore = "/tmp/cli-other/store"

  /// A plist that still starts this home, written in a way the installer does not write it.
  enum Accepted: CaseIterable {
    case asInstalled, spelledThroughALink, namedByTheProgramKeyToo

    func change(_ layout: HostLayout) throws {
      let service = layout.serviceBinary.path
      let store = layout.storeFolder.path
      switch self {
      case .asInstalled: return
      case .spelledThroughALink:
        try write(["ProgramArguments": ["/private" + service, "/private" + store]], layout)
      case .namedByTheProgramKeyToo:
        try write(["Program": service, "ProgramArguments": [service, store]], layout)
      }
    }
  }

  enum Refused: CaseIterable {
    case anotherProgram, anotherStore, anotherProgramKey
    case missing, forbidden, notAPropertyList, notADictionary
    case noArguments, oneArgument, threeArguments, relativeArgument, argumentNotText
    case programKeyNotText, relativeProgramKey

    func change(_ layout: HostLayout) throws {
      let service = layout.serviceBinary.path
      let store = layout.storeFolder.path
      let own = [service, store]
      let plist = layout.plistURL
      switch self {
      case .anotherProgram:
        try write(["ProgramArguments": [otherProgram, store]], layout)
      case .anotherStore:
        try write(["ProgramArguments": [service, otherStore]], layout)
      case .anotherProgramKey:
        try write(["Program": otherProgram, "ProgramArguments": own], layout)
      case .missing: try FileManager.default.removeItem(at: plist)
      case .forbidden:
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: plist.path)
      case .notAPropertyList: try Data("<plist><dict>".utf8).write(to: plist)
      case .notADictionary: try write(own, layout)
      case .noArguments: try write(["Label": HostLayout.launchAgentLabel], layout)
      case .oneArgument: try write(["ProgramArguments": [service]], layout)
      case .threeArguments: try write(["ProgramArguments": own + ["/tmp/cli-more"]], layout)
      case .relativeArgument:
        try write(["ProgramArguments": ["commline-service", store]], layout)
      case .argumentNotText: try write(["ProgramArguments": [service, 1] as [Any]], layout)
      case .programKeyNotText: try write(["Program": 1, "ProgramArguments": own], layout)
      case .relativeProgramKey:
        try write(["Program": "commline-service", "ProgramArguments": own], layout)
      }
    }

    /// What the refusal says it found.
    func finding(_ layout: HostLayout) -> String {
      let service = layout.serviceBinary.path
      let store = layout.storeFolder.path
      switch self {
      case .anotherProgram, .anotherProgramKey:
        return "starts program \(otherProgram) on store \(store)"
      case .anotherStore: return "starts program \(service) on store \(otherStore)"
      case .missing, .forbidden: return "it could not be read"
      case .notAPropertyList: return "it is not a property list"
      case .notADictionary: return "it is not a dictionary"
      case .noArguments, .oneArgument, .threeArguments, .relativeArgument, .argumentNotText:
        return "its ProgramArguments is missing or is not two absolute paths"
      case .programKeyNotText, .relativeProgramKey: return "its Program is not an absolute path"
      }
    }
  }

  @Test(arguments: Accepted.allCases)
  func test_recover_withAPlistOfThisHomeAndNoJob_loadsItAsBefore(_ plist: Accepted) throws {
    let world = try World()
    try world.launchd.bootout(label: HostLayout.launchAgentLabel, userID: 501)
    try plist.change(world.layout)
    let before = world.launchd.calls.count

    _ = try world.recover()

    let verbs = world.launchd.calls.dropFirst(before).map { String($0.prefix { $0 != " " }) }
    #expect(verbs == ["bootstrap"], "\(plist): nothing to stop, the service is loaded")
    let text = try String(contentsOf: world.layout.ownerTokenURL, encoding: .utf8)
    let fresh = try #require(
      CredentialToken(encoded: text.trimmingCharacters(in: .newlines)), "\(plist): a token")
    try OwnerRecoveryTests.World.identity(world.layout) {
      let actor = try $0.authenticate(fresh)
      #expect(actor == .owner, "\(plist): the new token is the owner's")
    }
  }

  /// What the refusal says to do, in the case recovery exists for: the token file is gone, so the
  /// install that rewrites the plist ends by asking for recovery, which then goes through.
  @Test func test_recover_afterInstallingAgainAsTheRefusalSays_goesThrough() throws {
    let world = try World()
    try Refused.anotherProgram.change(world.layout)
    try FileManager.default.removeItem(at: world.layout.ownerTokenURL)
    let service = FakeOwnerService()
    // The credential exists already, so the service will not issue another.
    _ = try service.exchange(WireRequest(token: nil, operation: "owner.credential"))
    let again = Installer(
      layout: world.layout, executableFolder: world.layout.binFolder, userID: 501,
      launchd: world.launchd, readiness: AlwaysReady(), connect: { _ in service })

    #expect(throws: InstallError.ownerCredentialUnavailable) { _ = try again.install() }
    _ = try world.recover()

    #expect(
      FileManager.default.fileExists(atPath: world.layout.ownerTokenURL.path),
      "the owner has a token file again")
  }

  @Test(arguments: Refused.allCases, [false, true])
  func test_recover_withAPlistThatIsNotThisHomes_isRefusedBeforeAnyChange(
    _ plist: Refused, jobIsLoaded: Bool
  ) throws {
    let world = try World()
    if !jobIsLoaded {
      try world.launchd.bootout(label: HostLayout.launchAgentLabel, userID: 501)
    }
    try plist.change(world.layout)
    let calls = world.launchd.calls
    let tokenFile = try Data(contentsOf: world.layout.ownerTokenURL)
    let name = "\(plist), job loaded: \(jobIsLoaded)"

    var refusal = "none"
    do { _ = try world.recover() } catch { refusal = "\(error)" }

    #expect(
      refusal.contains("the plist \(world.layout.plistURL.path) "),
      "\(name) names the plist: \(refusal)")
    #expect(refusal.contains(plist.finding(world.layout)), "\(name) says why: \(refusal)")
    #expect(
      refusal.contains("this home is \(world.layout.home.path), so nothing was changed"),
      "\(name) names the home: \(refusal)")
    #expect(
      refusal.contains("`commline install --home '\(world.layout.home.path)'`"),
      "\(name) says how to rewrite it: \(refusal)")
    #expect(world.launchd.calls == calls, "\(name) stops and loads nothing")
    let tokenFileAfter = try Data(contentsOf: world.layout.ownerTokenURL)
    #expect(tokenFileAfter == tokenFile, "\(name) leaves the token file")
    try OwnerRecoveryTests.World.identity(world.layout) {
      let actor = try $0.authenticate(world.oldToken)
      #expect(actor == .owner, "\(name) leaves the credential")
    }
  }
}

private func write(_ contents: Any, _ layout: HostLayout) throws {
  try PropertyListSerialization.data(fromPropertyList: contents, format: .xml, options: 0)
    .write(to: layout.plistURL)
}
