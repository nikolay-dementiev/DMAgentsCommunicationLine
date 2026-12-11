import Foundation
import Testing

/// The mail targets and the commline targets share one package but must not know each other's
/// code. The one link is a build-order one: the tests of the mail adapters start a real service,
/// so they need the two programs built before they run.
struct PackageBoundaryTests {
  struct ManifestTarget: Equatable {
    let name: String
    let dependencies: [String]
  }

  private static let mailPrefix = "AgentMail"
  private static let commlinePrefix = "CommunicationLine"
  private static let programs: Set<String> = ["commline", "commline-service"]
  private static let programConsumer = "AgentMailAdaptersTests"

  private static func isCommline(_ name: String) -> Bool {
    name.hasPrefix(commlinePrefix) || programs.contains(name)
  }

  static func violations(in targets: [ManifestTarget]) -> [String] {
    var found: [String] = []
    for target in targets {
      let isMail = target.name.hasPrefix(mailPrefix)
      for dependency in target.dependencies {
        let allowedProgram = target.name == programConsumer && programs.contains(dependency)
        if isMail, isCommline(dependency), !allowedProgram {
          found.append("\(target.name) depends on \(dependency): mail may not use commline")
        }
        if isCommline(target.name), dependency.hasPrefix(mailPrefix) {
          found.append("\(target.name) depends on \(dependency): commline may not use mail")
        }
      }
    }
    return found
  }

  // MARK: - The manifest of this package

  @Test func test_theManifest_hasNoDependencyBetweenTheMailTargetsAndTheCommlineTargets() throws {
    let targets = try Self.targetsOfThisPackage()

    #expect(
      targets.contains { $0.name == Self.programConsumer },
      "the adapters tests are in the manifest, so the check looks at the mail targets")
    #expect(
      targets.contains { $0.name == "AgentMailAdapters" && !$0.dependencies.isEmpty },
      "dependency edges were read: the mail adapters depend on the domain and application")
    #expect(
      targets.contains { $0.name == "CommunicationLineDomain" },
      "the commline targets are in the manifest too")
    let found = Self.violations(in: targets)
    #expect(found == [], "no edge between the two families: \(found)")
  }

  // MARK: - The check itself

  @Test func test_aMailTargetDependingOnACommlineTarget_isAViolation() {
    let found = Self.violations(in: [
      ManifestTarget(name: "AgentMailAdapters", dependencies: ["CommunicationLineDomain"])
    ])

    #expect(found.count == 1, "one edge, one violation: \(found)")
    #expect(found.first?.contains("AgentMailAdapters") == true, "names the target: \(found)")
  }

  @Test func test_aCommlineTargetDependingOnAMailTarget_isAViolation() {
    let found = Self.violations(in: [
      ManifestTarget(name: "CommunicationLineStore", dependencies: ["AgentMailDomain"]),
      ManifestTarget(name: "commline", dependencies: ["AgentMailAdapters"]),
    ])

    #expect(found.count == 2, "a library and a program are both caught: \(found)")
  }

  @Test func test_aMailTargetOtherThanTheAdaptersTests_dependingOnAProgram_isAViolation() {
    let found = Self.violations(in: [
      ManifestTarget(name: "AgentMailAdapters", dependencies: ["commline"]),
      ManifestTarget(name: "AgentMailApplicationTests", dependencies: ["commline-service"]),
    ])

    #expect(found.count == 2, "only the adapters tests may need the programs: \(found)")
  }

  @Test func test_theAdaptersTests_dependingOnTheTwoPrograms_isAllowed() {
    let found = Self.violations(in: [
      ManifestTarget(
        name: "AgentMailAdaptersTests",
        dependencies: ["AgentMailAdapters", "commline", "commline-service"])
    ])

    #expect(found == [], "the build-order edge is the one allowed link: \(found)")
  }

  @Test func test_theAdaptersTests_dependingOnACommlineLibrary_isStillAViolation() {
    let found = Self.violations(in: [
      ManifestTarget(name: "AgentMailAdaptersTests", dependencies: ["CommunicationLineWire"])
    ])

    #expect(found.count == 1, "the exception covers the two programs only: \(found)")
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
  private static func targetsOfThisPackage() throws -> [ManifestTarget] {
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
    try process.run()
    let outData = out.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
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
}
