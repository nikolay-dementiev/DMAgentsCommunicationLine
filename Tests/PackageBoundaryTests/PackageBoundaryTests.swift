import Foundation
import Testing

/// The mail targets and the commline targets share one package but must not know each other's
/// code. The only links are build-order ones: a test target that runs a program depends on it so
/// that the program is built before the tests run.
struct PackageBoundaryTests {
  struct ManifestTarget: Equatable {
    let name: String
    let dependencies: [String]
  }

  private static let mailPrefix = "AgentMail"
  private static let commlinePrefix = "CommunicationLine"
  private static let commlinePrograms: Set<String> = [
    "commline", "commline-agent", "commline-service", "commline-starter",
  ]
  private static let mailPrograms: Set<String> = [
    "agent-mail", "mail-settings", "mail-flip", "mail-status", "mail-retire", "mail-hook",
    "mail-wake", "commline-notifier",
  ]

  /// The programs each test target may depend on, and nothing else outside its own family.
  private static let allowedPrograms: [String: Set<String>] = [
    "AgentMailAdaptersTests": commlinePrograms,
    "AgentMailCLITests": ["agent-mail"],
    "AgentMailHookTests": commlinePrograms.union(["mail-hook"]),
    "AgentMailKitTests": mailPrograms,
  ]

  /// The one edge from a commline target to the mail family: the end-to-end tests run the mail
  /// programs that `commline install` places.
  private static let installTests = "CommunicationLineEndToEndTests"

  /// The one library of the other family those tests may link: the walk through the setup prompt
  /// answers the question `mail-settings` asks on a terminal, which only its code can take. No
  /// product target may.
  private static let walkLibrary = "AgentMailKit"

  private static func isMail(_ name: String) -> Bool {
    name.hasPrefix(mailPrefix) || mailPrograms.contains(name)
  }

  private static func isCommline(_ name: String) -> Bool {
    name.hasPrefix(commlinePrefix) || commlinePrograms.contains(name)
  }

  static func violations(in targets: [ManifestTarget]) -> [String] {
    var found: [String] = []
    for target in targets {
      for dependency in target.dependencies {
        let allowed = allowedPrograms[target.name]?.contains(dependency) == true
        if isMail(target.name), isCommline(dependency), !allowed {
          found.append("\(target.name) depends on \(dependency): mail may not use commline")
        }
        if isCommline(target.name), isMail(dependency),
          !(target.name == installTests
            && (mailPrograms.contains(dependency) || dependency == walkLibrary))
        {
          found.append("\(target.name) depends on \(dependency): commline may not use mail")
        }
        if isMail(target.name), mailPrograms.contains(dependency), !allowed {
          found.append("\(target.name) depends on the program \(dependency): not a test of it")
        }
      }
    }
    return found
  }

  // MARK: - The manifest of this package

  @Test func test_theManifest_hasNoDependencyBetweenTheMailTargetsAndTheCommlineTargets()
    async throws
  {
    let targets = try await Self.targetsOfThisPackage()

    #expect(
      targets.contains { $0.name == "AgentMailAdaptersTests" },
      "the adapters tests are in the manifest, so the check looks at the mail targets")
    #expect(
      Self.allowedPrograms.keys.allSatisfy { name in targets.contains { $0.name == name } },
      "every test target that may depend on a program is in the manifest")
    #expect(
      Self.mailPrograms.allSatisfy { name in targets.contains { $0.name == name } },
      "the five mail programs are in the manifest, so their edges are checked")
    #expect(
      targets.contains { $0.name == "AgentMailStack" && !$0.dependencies.isEmpty },
      "dependency edges were read: the mail stack depends on the domain and application")
    #expect(
      targets.contains { $0.name == "CommunicationLineDomain" },
      "the commline targets are in the manifest too")
    let found = Self.violations(in: targets)
    #expect(found == [], "no edge between the two families: \(found)")
  }

  /// The two families cannot share a constant, so the two copies are compared here.
  @Test func test_theMailPrograms_reportTheSameReleaseAsCommline() throws {
    let commline = try Self.release(in: "Sources/CommunicationLineDomain/ProductVersion.swift")
    let mail = try Self.release(in: "Sources/AgentMailDomain/AgentMailVersion.swift")

    #expect(mail == commline, "one release, one number: \(mail) and \(commline)")
  }

  private static func release(in path: String) throws -> String {
    let text = try String(contentsOf: packageRoot().appendingPathComponent(path), encoding: .utf8)
    guard let found = text.firstMatch(of: /static let current = "([0-9.]+)"/) else {
      throw ManifestError(description: "\(path) names no release")
    }
    return String(found.1)
  }

  // MARK: - The check itself

  @Test func test_aMailTargetDependingOnACommlineTarget_isAViolation() {
    let found = Self.violations(in: [
      ManifestTarget(name: "AgentMailStack", dependencies: ["CommunicationLineDomain"])
    ])

    #expect(found.count == 1, "one edge, one violation: \(found)")
    #expect(found.first?.contains("AgentMailStack") == true, "names the target: \(found)")
  }

  @Test func test_aCommlineTargetDependingOnAMailTarget_isAViolation() {
    let found = Self.violations(in: [
      ManifestTarget(name: "CommunicationLineStore", dependencies: ["AgentMailDomain"]),
      ManifestTarget(name: "commline", dependencies: ["AgentMailStack"]),
    ])

    #expect(found.count == 2, "a library and a program are both caught: \(found)")
  }

  @Test func test_onlyTheEndToEndTests_mayLinkTheMailKit() {
    let found = Self.violations(in: [
      ManifestTarget(name: "CommunicationLineEndToEndTests", dependencies: ["AgentMailKit"]),
      ManifestTarget(name: "CommunicationLineSetup", dependencies: ["AgentMailKit"]),
      ManifestTarget(name: "CommunicationLineSetupTests", dependencies: ["AgentMailKit"]),
    ])

    #expect(found.count == 2, "a product target and another test target are caught: \(found)")
  }

  @Test func test_aMailTargetWithoutAProgramExemption_dependingOnACommlineProgram_isAViolation() {
    let found = Self.violations(in: [
      ManifestTarget(name: "AgentMailStack", dependencies: ["commline"]),
      ManifestTarget(name: "AgentMailApplicationTests", dependencies: ["commline-service"]),
    ])

    #expect(found.count == 2, "only the adapters tests may need the programs: \(found)")
  }

  @Test func test_theAdaptersTests_dependingOnTheTwoCommlinePrograms_isAllowed() {
    let found = Self.violations(in: [
      ManifestTarget(
        name: "AgentMailAdaptersTests",
        dependencies: ["AgentMailStack", "commline", "commline-service"])
    ])

    #expect(found == [], "the build-order edge is the one allowed link: \(found)")
  }

  @Test func test_theAdaptersTests_dependingOnACommlineLibrary_isStillAViolation() {
    let found = Self.violations(in: [
      ManifestTarget(name: "AgentMailAdaptersTests", dependencies: ["CommunicationLineWire"])
    ])

    #expect(found.count == 1, "the exception covers the two programs only: \(found)")
  }

  @Test func test_theEndToEndTests_dependingOnTheMailPrograms_isNotAViolation() {
    let found = Self.violations(in: [
      ManifestTarget(
        name: "CommunicationLineEndToEndTests",
        dependencies: ["commline", "agent-mail", "mail-flip"])
    ])

    #expect(found == [], "the tests of the install run what it places: \(found)")
  }

  @Test func test_anyOtherEdgeToTheMailFamily_isStillAViolation() {
    let found = Self.violations(in: [
      ManifestTarget(name: "CommunicationLineEndToEndTests", dependencies: ["AgentMailStack"]),
      ManifestTarget(name: "CommunicationLineInstallTests", dependencies: ["agent-mail"]),
      ManifestTarget(name: "CommunicationLineInstall", dependencies: ["agent-mail"]),
    ])

    #expect(found.count == 3, "one target, the five programs, nothing else: \(found)")
  }

  @Test func test_aMailProgram_dependingOnACommlineTarget_isAViolation() {
    let found = Self.violations(in: [
      ManifestTarget(name: "agent-mail", dependencies: ["CommunicationLineDomain"]),
      ManifestTarget(name: "mail-flip", dependencies: ["commline"]),
    ])

    #expect(found.count == 2, "a mail program is a mail target although its name differs: \(found)")
  }

  @Test func test_aCommlineTarget_dependingOnAMailProgramOrLibrary_isAViolation() {
    let found = Self.violations(in: [
      ManifestTarget(name: "commline-service", dependencies: ["agent-mail"]),
      ManifestTarget(name: "CommunicationLineWire", dependencies: ["AgentMailKit"]),
    ])

    #expect(
      found.count == 2, "commline may use neither a mail program nor a mail library: \(found)")
  }

  @Test func test_theCLITests_dependingOnTheMailCommand_isAllowedButNotOnAnotherProgram() {
    let allowed = Self.violations(in: [
      ManifestTarget(name: "AgentMailCLITests", dependencies: ["AgentMailCLI", "agent-mail"])
    ])
    let refused = Self.violations(in: [
      ManifestTarget(name: "AgentMailCLITests", dependencies: ["mail-flip", "commline-service"])
    ])

    #expect(allowed == [], "the CLI tests run agent-mail: \(allowed)")
    #expect(refused.count == 2, "any other program is a violation: \(refused)")
  }

  @Test func test_theKitTests_dependingOnTheFiveMailPrograms_isAllowedButNotOnCommline() {
    let allowed = Self.violations(in: [
      ManifestTarget(
        name: "AgentMailKitTests",
        dependencies: [
          "AgentMailKit", "agent-mail", "mail-settings", "mail-flip", "mail-status", "mail-retire",
        ])
    ])
    let refused = Self.violations(in: [
      ManifestTarget(name: "AgentMailKitTests", dependencies: ["commline"])
    ])

    #expect(allowed == [], "the kit tests run the five mail programs: \(allowed)")
    #expect(refused.count == 1, "the kit tests may not run commline: \(refused)")
  }

  @Test func test_aMailLibrary_dependingOnAMailProgram_isAViolation() {
    let found = Self.violations(in: [
      ManifestTarget(name: "AgentMailKit", dependencies: ["mail-flip"])
    ])

    #expect(found.count == 1, "only a test target may depend on a program: \(found)")
  }

  // MARK: - Reading the manifest

  private struct ManifestError: Error, CustomStringConvertible {
    let description: String
  }

  private static func packageRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  }

  /// `swift package dump-package` with its own scratch folder, so it does not wait for the build
  /// folder that the running `swift test` holds.
  private static func targetsOfThisPackage() async throws -> [ManifestTarget] {
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("boundary-\(UUID().uuidString)")
    defer {
      do {
        if FileManager.default.fileExists(atPath: scratch.path) {
          try FileManager.default.removeItem(at: scratch)
        }
      } catch {
        Issue.record("could not remove \(scratch.path): \(error)")
      }
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
    process.arguments = [
      "package", "--package-path", packageRoot().path, "--scratch-path", scratch.path,
      "dump-package",
    ]
    let out = Pipe()
    // Standard error goes to a file, so a noisy child cannot fill a pipe nobody is reading.
    let errURL = scratch.deletingLastPathComponent()
      .appendingPathComponent("boundary-err-\(UUID().uuidString)")
    guard FileManager.default.createFile(atPath: errURL.path, contents: nil) else {
      throw ManifestError(description: "could not create \(errURL.path)")
    }
    let errHandle = try FileHandle(forWritingTo: errURL)
    defer {
      do {
        try errHandle.close()
        try FileManager.default.removeItem(at: errURL)
      } catch {
        Issue.record("could not clean up \(errURL.path): \(error)")
      }
    }
    process.standardOutput = out
    process.standardError = errHandle
    let outData = try await OffPool.read(from: process, out: out)
    let errData = (try? Data(contentsOf: errURL)) ?? Data()
    guard process.terminationStatus == 0 else {
      throw ManifestError(
        description:
          "swift package dump-package failed (\(process.terminationStatus)): "
          + String(decoding: errData, as: UTF8.self))
    }
    guard
      let manifest = try JSONSerialization.jsonObject(with: outData) as? [String: Any],
      let targets = manifest["targets"] as? [[String: Any]]
    else { throw ManifestError(description: "the manifest document has no targets") }
    return try targets.map { target in
      guard let name = target["name"] as? String else {
        throw ManifestError(description: "a target in the manifest has no name")
      }
      var dependencies: [String] = []
      for dependency in target["dependencies"] as? [[String: Any]] ?? [] {
        guard
          let dependencyName = dependency.values.compactMap({ ($0 as? [Any])?.first as? String })
            .first
        else {
          throw ManifestError(
            description: "\(name) has a dependency of an unknown shape: \(dependency)")
        }
        dependencies.append(dependencyName)
      }
      return ManifestTarget(name: name, dependencies: dependencies)
    }
  }

  // MARK: - launchd stays in one place

  @Test func test_onlyTheLaunchdWrapperAndTheEntryPointTouchLaunchd() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let sources = root.appendingPathComponent("Sources")
    let allowed: Set<String> = [
      "Sources/CommunicationLineInstall/SystemLaunchd.swift", "Sources/commline/main.swift",
    ]
    var offenders: [String] = []
    let walker = try #require(
      FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil), "sources")
    for case let file as URL in walker where file.pathExtension == "swift" {
      let relative = String(file.path.dropFirst(root.path.count + 1))
      let text = try String(contentsOf: file, encoding: .utf8)
      let touches = text.contains("SystemLaunchd(") || text.contains("\"/bin/launchctl\"")
      if touches, !allowed.contains(relative) { offenders.append(relative) }
    }

    #expect(offenders.isEmpty, "a program that starts launchd by itself: \(offenders)")
  }
}
