import CommunicationLineCLI
import CommunicationLineWire
import Darwin
import Foundation

/// One way a command line fails, driven against a fake connection and a fake host.
struct FailurePath {
  let name: String
  let arguments: [String]
  let status: CommandExitStatus
  /// The code of the error document under `--json`.
  let code: String
  /// What standard error holds in text mode, line by line.
  let text: [String]
  /// The message of the error document, where it is not the sentence of text mode.
  var jsonMessage: String?
  /// False for a command that refuses `--json`: asking for it is then the failure.
  var takesJSON = true
  var host: @Sendable () -> FakeHost = { FakeHost() }
  var missingFolders: Set<String> = []
  var userID = UInt32(geteuid())
  var reserveTokenFile: @Sendable (String) throws -> any ReservedTokenFile = {
    try RunnerEnvironment.privateTokenFile($0)
  }
  /// Makes a fresh answer script, so that a path can be run more than once.
  var answers: @Sendable () -> @Sendable (WireRequest) throws -> WireResponse = {
    { _ in .success() }
  }

  /// The sentence of text mode without the program's name, the help pointer and a code in front.
  var message: String {
    if let jsonMessage { return jsonMessage }
    let line = text.last { !$0.hasPrefix("commline: see ") } ?? ""
    let sentence = line.dropFirst("commline: ".count)
    let named = "\(code): "
    let refusal = WireErrorCode(rawValue: code) != nil
    return String(refusal && sentence.hasPrefix(named) ? sentence.dropFirst(named.count) : sentence)
  }

  func harness(
    encode: @escaping @Sendable (WireValue) throws -> Data = { try WireCoding.encode($0) }
  ) -> CLIHarness {
    let harness = CLIHarness(
      host: host(), userID: userID, encode: encode, reserveTokenFile: reserveTokenFile,
      answer: answers())
    harness.missingFolders = missingFolders
    return harness
  }
}

/// Answers the requests of one run in order; the last step answers every request after it.
final class Script: @unchecked Sendable {
  private let lock = NSLock()
  private var steps: [Result<WireResponse, any Error>]

  init(_ steps: [Result<WireResponse, any Error>]) { self.steps = steps }

  func next(_: WireRequest) throws -> WireResponse {
    try lock.withLock { steps.count > 1 ? steps.removeFirst() : steps[0] }.get()
  }
}

/// The files the failing command lines name, in one private folder.
struct FailureFiles {
  let folder: String

  var token: String { folder + "/token" }
  var looseToken: String { folder + "/loose-token" }
  var emptyToken: String { folder + "/empty-token" }
  var binaryBody: String { folder + "/binary-body" }
  var missing: String { folder + "/missing" }
  /// A file that does not exist, for a command that creates it.
  var newToken: String { folder + "/new-token" }

  init() throws {
    folder = "/tmp/clf-" + UUID().uuidString.prefix(8).lowercased()
    try FileManager.default.createDirectory(
      atPath: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    try write(token, Data("tok-0123456789\n".utf8), mode: 0o600)
    try write(looseToken, Data("tok-0123456789\n".utf8), mode: 0o644)
    try write(emptyToken, Data("\n".utf8), mode: 0o600)
    try write(binaryBody, Data([0xFF, 0xFE, 0x00]), mode: 0o600)
  }

  private func write(_ path: String, _ data: Data, mode: mode_t) throws {
    guard FileManager.default.createFile(atPath: path, contents: data), chmod(path, mode) == 0
    else { throw CocoaError(.fileWriteUnknown) }
  }

  func remove() throws { try FileManager.default.removeItem(atPath: folder) }
}
