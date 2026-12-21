import AgentMailShared
import CryptoKit
import Foundation

/// The mail steps of a plan of `commline setup plan`, read strictly: only `init` and `add-agent`
/// with the options setup writes, and only the files those touch.
struct ApplyPlan {
  struct Add {
    let name: String
    let family: String
    let mailbox: String
    let role: String
    let createsMailbox: Bool
    let stateDir: String
    /// The command line without the subcommand, as `add-agent` reads it.
    let arguments: [String]
  }

  struct Write {
    let path: String
    let before: String?
  }

  var initializes = false
  var adds: [Add] = []
  /// The files of each step, by the position of its agent in `adds`; `init` has none.
  var writes: [Int?: [Write]] = [:]

  private static let limit = 1 << 20
  private static let valued: Set<String> = [
    "--family", "--mailbox", "--role", "--state-dir", "--settings-dir",
  ]

  static func read(path: String, sha256: String, settingsDir: String) throws -> ApplyPlan {
    let data: Data
    do {
      data = try NoFollow.readData(path)
    } catch {
      throw KitFailure(code: "plan_invalid", message: "\(path) cannot be read: \(error)")
    }
    guard data.count <= limit, hex(data) == sha256 else {
      throw KitFailure(code: "plan_changed", message: "\(path) is not the file that was approved")
    }
    guard let document = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      document["version"] as? Int == 1, let steps = document["steps"] as? [[String: Any]]
    else { throw invalid("is not a plan of version 1") }
    var plan = ApplyPlan()
    for step in steps where step["program"] as? String == "mail-settings" {
      try plan.take(step, settingsDir: settingsDir)
    }
    return plan
  }

  static func hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private static func invalid(_ what: String) -> KitFailure {
    KitFailure(code: "plan_invalid", message: "the plan \(what)")
  }

  private mutating func take(_ step: [String: Any], settingsDir: String) throws {
    guard let arguments = step["arguments"] as? [String], let command = arguments.first,
      !arguments.contains(where: { $0.unicodeScalars.contains(where: controls.contains) }),
      let files = step["writes"] as? [[String: String]]
    else { throw Self.invalid("has a step that cannot be read") }
    var words = Array(arguments.dropFirst())
    let name = command == "add-agent" && !words.isEmpty ? words.removeFirst() : nil
    var values: [String: String] = [:]
    var creates = false
    var rest = words[...]
    while let word = rest.popFirst() {
      if word == "--create-mailbox", command == "add-agent", !creates {
        creates = true
      } else if Self.valued.contains(word), values[word] == nil, let value = rest.popFirst(),
        !value.hasPrefix("-")
      {
        values[word] = value
      } else {
        throw Self.invalid("has the option \(word), which setup does not write")
      }
    }
    let folder = (settingsDir as NSString).standardizingPath
    guard values["--settings-dir"].map({ ($0 as NSString).standardizingPath }) == folder else {
      throw Self.invalid("names another settings folder than \(settingsDir)")
    }
    let master = "\(values["--settings-dir"] ?? folder)/\(MasterStore.masterName)"
    var index: Int?
    var expected: Set<String> = [master]
    if command == "init", values.count == 1 {
      initializes = true
    } else if command == "add-agent", let name, !name.hasPrefix("-"),
      let family = values["--family"], let mailbox = values["--mailbox"],
      let role = values["--role"], let stateDir = values["--state-dir"]
    {
      index = adds.count
      adds.append(
        Add(
          name: name, family: family, mailbox: mailbox, role: role, createsMailbox: creates,
          stateDir: stateDir,
          arguments: Array(arguments.dropFirst())))
      expected.insert(
        "\(values["--settings-dir"] ?? folder)/agents_settings_\(name).sh")
      if creates { expected.insert(mailbox) }
    } else {
      throw Self.invalid("has the step \(command), which this tool does not run")
    }
    let listed = try files.map { file in
      guard let path = file["path"], let before = file["before"] else {
        throw Self.invalid("has a file that cannot be read")
      }
      return Write(path: path, before: before == "absent" ? nil : before)
    }
    guard Set(listed.map(\.path)) == expected else {
      throw Self.invalid("lists other files than its step writes")
    }
    writes[index] = listed
  }

  private var controls: CharacterSet { .controlCharacters }
}
