import Foundation
import Testing

/// All test targets are linked into one test process whose cooperative pool is about one thread per
/// core (one thread under the strict-pool setting). A test that blocks such a thread in `sleep`,
/// `waitUntilExit`, a semaphore wait or a blocking read starves every timer of the other tests, so
/// deadlines fail for reasons that have nothing to do with the code under test. Blocking work runs
/// on a thread of its own, through the helpers of the allow-list below, and nowhere else.
struct BlockingPrimitiveGuardTests {
  /// Files that may name a blocking primitive, each with the reason it is safe: the call runs on a
  /// thread of its own, never on the pool.
  static let allowList: [String: String] = [
    "Sources/AgentMailTestSupport/OffPool.swift": "the off-pool helpers of the mail targets",
    "Tests/CommunicationLineEndToEndTests/Processes.swift":
      "the off-pool helpers of the end-to-end target",
    "Tests/CommunicationLineServiceTests/OffPool.swift":
      "the off-pool helpers of the service tests",
    "Tests/CommunicationLineInstallTests/OffPool.swift":
      "the off-pool helpers of the install tests",
    "Tests/CommunicationLineStoreTests/OffPool.swift": "the off-pool helpers of the store tests",
    "Tests/CommunicationLineCLITests/OffPool.swift": "the off-pool helpers of the CLI tests",
    "Tests/CommunicationLineServiceTests/DeadlineIndependenceTests.swift":
      "fills the shared dispatch queue on purpose; it never blocks the concurrency pool",
    "Tests/PackageBoundaryTests/OffPool.swift": "the off-pool helper of the boundary tests",
    "Tests/PackageBoundaryTests/BlockingPrimitiveGuardTests.swift": "this guard names them",
    "Tests/CommunicationLineInstallTests/HostServicesTests.swift":
      "the fake server waits on its own serving threads; one join of a thread that ends at once",
    "Tests/CommunicationLineInstallTests/ManifestLockTests.swift":
      "waits only inside offPool closures or on the listing thread under test",
    "Tests/CommunicationLineServiceTests/ParkedWaitReauthenticationTests.swift":
      "waits only inside offPool closures",
    "Tests/CommunicationLineServiceTests/ServiceHostTests.swift":
      "waits only inside offPool closures, detached threads, or the stop of the trickle thread",
    "Tests/CommunicationLineStoreTests/InboxQuotaTests.swift":
      "waits only on detached threads or inside offPool closures",
    "Tests/CommunicationLineStoreTests/MessageConcurrencyTests.swift":
      "waits only on detached threads or inside offPool closures",
    "Tests/CommunicationLineStoreTests/MessageWaitTests.swift":
      "the signal helper sleeps on a detached thread",
  ]

  private static let primitives: [(name: String, pattern: String)] = [
    ("Thread.sleep", #"Thread\.sleep"#),
    ("usleep", #"\busleep\("#),
    ("sleep", #"(?<![\w.])sleep\((?!for[ :])"#),
    ("waitUntilExit", #"waitUntilExit"#),
    ("pollUntilExit", #"pollUntilExit"#),
    ("a semaphore or group wait", #"\.wait\((\)|timeout: *(\.now|DispatchTime|\.distantFuture))"#),
    ("readDataToEndOfFile", #"readDataToEndOfFile"#),
    ("availableData", #"\.availableData"#),
    ("concurrentPerform", #"concurrentPerform"#),
  ]

  /// The blocking primitives named on the lines of `text`, as "line N: name". Comment lines are
  /// not code and are skipped.
  static func hits(in text: String) -> [String] {
    var found: [String] = []
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    for (index, line) in lines.enumerated() {
      let trimmed = line.drop { $0 == " " }
      if trimmed.hasPrefix("//") { continue }
      for primitive in primitives
      where line.range(of: primitive.pattern, options: .regularExpression) != nil {
        found.append("line \(index + 1): \(primitive.name)")
      }
    }
    return found
  }

  private static func packageRoot() -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  /// The files that must stay free of blocking primitives, relative to the package root.
  static func scannedFiles(root rawRoot: URL) throws -> [String] {
    let root = rawRoot.resolvingSymlinksInPath()
    var files: [String] = []
    for base in ["Tests", "Sources/AgentMailTestSupport"] {
      let folder = root.appendingPathComponent(base)
      guard
        let walker = FileManager.default.enumerator(
          at: folder, includingPropertiesForKeys: nil)
      else { throw GuardError(description: "cannot read \(folder.path)") }
      for case let url as URL in walker where url.pathExtension == "swift" {
        files.append(String(url.resolvingSymlinksInPath().path.dropFirst(root.path.count + 1)))
      }
    }
    return files.sorted()
  }

  struct GuardError: Error, CustomStringConvertible { let description: String }

  static func violations(root: URL, allowList: [String: String]) throws -> [String] {
    var found: [String] = []
    for path in try scannedFiles(root: root) where allowList[path] == nil {
      let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
      found += hits(in: text).map { "\(path) \($0)" }
    }
    return found
  }

  // MARK: - The repository

  @Test func test_theTestSources_nameNoBlockingPrimitiveOutsideTheOffPoolHelpers() throws {
    let root = Self.packageRoot()
    let scanned = try Self.scannedFiles(root: root)
    #expect(
      scanned.contains("Tests/PackageBoundaryTests/BlockingPrimitiveGuardTests.swift"),
      "the scan reads the test sources, so an empty result means clean")
    #expect(
      scanned.contains("Sources/AgentMailTestSupport/OffPool.swift"),
      "the scan reads the shared test support too")
    let found = try Self.violations(root: root, allowList: Self.allowList)
    #expect(found == [], "blocking primitives on the pool: \(found)")
  }

  @Test func test_everyAllowListedFile_exists() throws {
    let root = Self.packageRoot()
    for path in Self.allowList.keys {
      #expect(
        FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path),
        "\(path) is on the allow-list but is gone")
    }
  }

  // MARK: - The check itself

  @Test(arguments: [
    "Thread.sleep(forTimeInterval: 1)", "usleep(5)", "sleep(1)", "process.waitUntilExit()",
    "process.pollUntilExit()", "semaphore.wait(timeout: .now())", "group.wait()",
    "pipe.fileHandleForReading.readDataToEndOfFile()", "handle.availableData",
    "DispatchQueue.concurrentPerform(iterations: 2) { _ in }",
  ])
  func test_aBlockingPrimitive_isFound(line: String) {
    #expect(Self.hits(in: "func f() {\n  \(line)\n}").count >= 1, "\(line) is reported")
  }

  @Test(arguments: [
    "try await Task.sleep(for: .seconds(1))", "// Thread.sleep(forTimeInterval: 1)",
    "let asleep = true", "await offPool { work() }",
  ])
  func test_aNonBlockingLine_isNotFound(line: String) {
    #expect(Self.hits(in: line) == [], "\(line) is not blocking code")
  }

  @Test func test_aPlantedSleepInAFile_isAViolation() throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("guard-\(UUID().uuidString)")
    let tests = root.appendingPathComponent("Tests/Some")
    try FileManager.default.createDirectory(at: tests, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("Sources/AgentMailTestSupport"),
      withIntermediateDirectories: true)
    defer {
      do { try FileManager.default.removeItem(at: root) } catch {
        Issue.record("could not remove \(root.path): \(error)")
      }
    }
    try "func f() { Thread.sleep(forTimeInterval: 1) }\n".write(
      to: tests.appendingPathComponent("A.swift"), atomically: true, encoding: .utf8)

    let found = try Self.violations(root: root, allowList: [:])
    #expect(found == ["Tests/Some/A.swift line 1: Thread.sleep"], "the planted sleep is named")
    let allowed = try Self.violations(
      root: root, allowList: ["Tests/Some/A.swift": "an off-pool helper"])
    #expect(allowed == [], "an allow-listed file is not reported")
  }
}
