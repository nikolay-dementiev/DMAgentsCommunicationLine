import CommunicationLineCLI
import CommunicationLineWire
import Foundation
import Testing

/// What a failing command line prints under `--json`: one error document on standard error,
/// nothing on standard output, and the exit status of text mode.
struct FailureJSONTests {
  private static func table(_ files: FailureFiles) -> [FailurePath] {
    FailurePath.usage(files) + FailurePath.tokens(files) + FailurePath.service(files)
      + FailurePath.waiter(files) + FailurePath.host(files)
  }

  /// The codes whose error object holds more than the code and the message.
  private static let moreFields = [
    "answers_refused": ["field", "file", "reason"], "plan_checks_failed": ["failures"],
    "apply_refused": ["file", "reason"], "apply_incomplete": ["file", "reason"],
    "undo_refused": ["file", "reason"], "undo_incomplete": ["file", "reason"],
  ]

  /// Runs a line that fails and returns the code and message of the one document it printed.
  private func document(
    _ arguments: [String], on harness: CLIHarness, status: CommandExitStatus, _ name: String
  ) -> (code: String, message: String)? {
    let exit = harness.run(arguments)

    #expect(exit == status.rawValue, "\(name): exit status")
    #expect(harness.standardOutput.isEmpty, "\(name): nothing on standard output")
    let lines = harness.standardError.split(separator: "\n", omittingEmptySubsequences: false)
    guard lines.count == 2, lines[1].isEmpty,
      let object = try? JSONSerialization.jsonObject(with: Data(lines[0].utf8)),
      let document = object as? [String: [String: Any]], Array(document.keys) == ["error"],
      let error = document["error"], let code = error["code"] as? String,
      error.keys.sorted() == (["code", "message"] + (Self.moreFields[code] ?? [])).sorted(),
      let message = error["message"] as? String
    else {
      Issue.record("\(name): not exactly one error document: \(harness.standardError)")
      return nil
    }
    return (code, message)
  }

  @Test func test_everyFailure_printsOneErrorDocumentAndNothingElse() throws {
    let files = try FailureFiles()
    defer { #expect(throws: Never.self, "the fixture folder is removed") { try files.remove() } }

    for path in Self.table(files) {
      let status = path.takesJSON ? path.status : .usage
      guard
        let answer = document(
          ["--json"] + path.arguments, on: path.harness(), status: status, path.name)
      else { continue }
      if path.takesJSON {
        #expect(answer.code == path.code, "\(path.name): code")
        #expect(answer.message == path.message, "\(path.name): message")
      } else {
        #expect(answer.code == "usage", "\(path.name): asking for JSON is the fault")
        #expect(
          answer.message.hasPrefix("--json does not apply to "), "\(path.name): \(answer.message)")
      }
    }
  }

  @Test func test_theTable_drivesEveryCodeAndEveryClassOfRefusal() throws {
    let files = try FailureFiles()
    defer { #expect(throws: Never.self, "the fixture folder is removed") { try files.remove() } }

    let driven = Set(Self.table(files).filter(\.takesJSON).map(\.code))
    let missing = Set(CLIErrorCode.allCases.map(\.rawValue)).subtracting(driven)
    let classes = Set(driven.compactMap { WireErrorCode(rawValue: $0)?.errorClass.rawValue })

    #expect(missing.isEmpty, "every code of the command line is driven: \(missing)")
    #expect(
      classes == [
        "request", "authentication", "permission", "notFound", "invalidInput", "internal",
      ], "a refusal of every class is driven")
  }

  @Test func test_aLineThatAsksForJSONItself_failsWithADocument() {
    let cases: [([String], String)] = [
      (
        ["family", "migrate", "--store", "/s", "--plan", "/p.json", "--dry-run", "--json"],
        "--dry-run prints a list of what would be created; it takes no --json"
      ),
      (["inbox", "--json=1"], "--json takes no value"),
    ]
    for (arguments, message) in cases {
      let name = arguments.joined(separator: " ")
      let answer = document(arguments, on: CLIHarness(), status: .usage, name)

      #expect(answer?.code == "usage", "\(name): code")
      #expect(answer?.message == message, "\(name): message")
    }
  }

  @Test func test_aDocumentThatCannotBeEncoded_keepsItsCodeAndStatus() throws {
    let files = try FailureFiles()
    defer { #expect(throws: Never.self, "the fixture folder is removed") { try files.remove() } }
    let names = ["refusal unknown_token", "no service"]
    let paths = FailurePath.service(files).filter { names.contains($0.name) }
    #expect(paths.count == names.count, "both rows are in the table")

    for path in paths {
      let harness = path.harness(encode: { _ in throw FailurePath.Boom() })
      let answer = document(
        ["--json"] + path.arguments, on: harness, status: path.status, path.name)

      #expect(answer?.code == path.code, "\(path.name): code")
      #expect(
        answer?.message == "cannot encode the message of this error", "\(path.name): message")
    }
  }

  @Test func test_aResultThatCannotBeEncoded_isAFailureOfItsOwn() throws {
    let files = try FailureFiles()
    defer { #expect(throws: Never.self, "the fixture folder is removed") { try files.remove() } }
    let cases: [([String], String)] = [
      (["inbox", "--token-file", files.token], "cannot encode the answer: boom"),
      (
        ["owner", "init", "--token-out", files.newToken],
        "cannot encode the answer: boom; the token is in \(files.newToken)"
      ),
    ]
    for (arguments, message) in cases {
      let once = FailsOnce()
      let harness = CLIHarness(
        encode: { try once.encode($0) },
        answer: { _ in .success(.object(["token": .string("tok-new")])) })
      let line = arguments + ["--store", "/s", "--json"]
      let answer = document(line, on: harness, status: .failure, arguments[0])

      #expect(answer?.code == "commline_failed", "\(arguments[0]): code")
      #expect(answer?.message == message, "\(arguments[0]): message")
    }
  }

  @Test func test_theWordJSONTakenAsAValue_isNotTheFlag() {
    let harness = CLIHarness()

    let status = harness.run(["inbox", "--store", "/s", "--token-file", "--json"])

    #expect(status == CommandExitStatus.tokenInput.rawValue, "the exit status of text mode")
    #expect(
      harness.standardError
        == "commline: cannot read the token file --json: No such file or directory\n",
      "text, because --json named the token file")
  }
}

/// Fails to encode the first value it is given, which is the result, and encodes the ones after it.
private final class FailsOnce: @unchecked Sendable {
  private let lock = NSLock()
  private var failed = false

  func encode(_ value: WireValue) throws -> Data {
    let first = lock.withLock {
      defer { failed = true }
      return !failed
    }
    if first { throw FailurePath.Boom() }
    return try WireCoding.encode(value)
  }
}
