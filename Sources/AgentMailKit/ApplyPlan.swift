import AgentMailShared
import CryptoKit
import Foundation

/// The mail steps of a plan of `commline setup plan` or `setup undo`, read strictly: only `init`,
/// `add-agent` and `remove-agent` with the options setup writes, and only the files those touch.
struct ApplyPlan {
  struct FileSeat {
    let mailbox: String
    let role: String
    let createsMailbox: Bool
  }

  /// An agent on commline: what `commline agent add` made for it, which only the run knows.
  struct Principal {
    let id: String
    let tokenFile: String
    let store: String

    /// The program installed beside the store.
    var binary: String {
      (store as NSString).deletingLastPathComponent + "/bin/commline"
    }
  }

  enum Channel {
    case file(FileSeat)
    case commline(Principal)
  }

  struct Add {
    let name: String
    let family: String
    let channel: Channel
    let stateDir: String
    /// The command line without the subcommand, as `add-agent` reads it.
    let arguments: [String]

    var fileSeat: FileSeat? {
      guard case .file(let seat) = channel else { return nil }
      return seat
    }
  }

  struct Write {
    let path: String
    let before: String?
  }

  var initializes = false
  var adds: [Add] = []
  /// The agents to take out. A plan adds or removes, never both.
  var removals: [Add] = []
  /// The files of each step, by the position of its agent in `adds`; `init` has none.
  var writes: [Int?: [Write]] = [:]

  private static let limit = 1 << 20
  private static let valued: Set<String> = [
    "--family", "--mailbox", "--role", "--state-dir", "--settings-dir", "--principal",
    "--token-file", "--store",
  ]

  static func read(
    path: String, sha256: String, settingsDir: String, binds: [String]
  ) throws -> ApplyPlan {
    var unused = try bindings(binds)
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
      try plan.take(step, settingsDir: settingsDir, binds: &unused)
    }
    guard unused.isEmpty else { throw invalid("has no agent for a given --bind") }
    guard plan.removals.isEmpty || (plan.adds.isEmpty && !plan.initializes) else {
      throw invalid("both adds and removes agents")
    }
    return plan
  }

  static func hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private static func invalid(_ what: String) -> KitFailure {
    KitFailure(code: "plan_invalid", message: "the plan \(what)")
  }

  /// `--bind name=principal-id`. The id becomes part of a path, so it is one plain word.
  private static func bindings(_ words: [String]) throws -> [String: String] {
    var binds: [String: String] = [:]
    let plain = CharacterSet(
      charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
    for word in words {
      let parts = word.split(separator: "=", omittingEmptySubsequences: false).map(String.init)
      guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty, binds[parts[0]] == nil,
        parts[1].unicodeScalars.allSatisfy(plain.contains), !parts[1].hasPrefix("-")
      else { throw invalid("cannot be bound with \(word)") }
      binds[parts[0]] = parts[1]
    }
    return binds
  }

  private mutating func take(
    _ step: [String: Any], settingsDir: String, binds: inout [String: String]
  ) throws {
    guard let arguments = step["arguments"] as? [String], let command = arguments.first,
      !arguments.contains(where: { $0.unicodeScalars.contains(where: controls.contains) }),
      let files = step["writes"] as? [[String: String]]
    else { throw Self.invalid("has a step that cannot be read") }
    var words = Array(arguments.dropFirst())
    let agentStep = command == "add-agent" || command == "remove-agent"
    let name = agentStep && !words.isEmpty ? words.removeFirst() : nil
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
    } else if command == "remove-agent", let name, !name.hasPrefix("-"),
      let family = values["--family"], let stateDir = values["--state-dir"]
    {
      removals.append(
        Add(
          name: name, family: family, channel: try removed(values), stateDir: stateDir,
          arguments: [name]))
      expected.insert("\(values["--settings-dir"] ?? folder)/agents_settings_\(name).sh")
    } else if command == "add-agent", let name, !name.hasPrefix("-"),
      let family = values["--family"], let stateDir = values["--state-dir"]
    {
      index = adds.count
      var words = Array(arguments.dropFirst())
      let channel: Channel
      if values["--principal"] == nil {
        channel = .file(try seat(values, creates: creates))
        if creates, let mailbox = values["--mailbox"] { expected.insert(mailbox) }
      } else {
        let principal = try bound(name, values: values, creates: creates, binds: &binds)
        channel = .commline(principal)
        words = words.map {
          $0 == "<principal:\(name)>"
            ? principal.id : $0 == "<token:\(name)>" ? principal.tokenFile : $0
        }
        words += ["--binary", principal.binary]
      }
      adds.append(
        Add(name: name, family: family, channel: channel, stateDir: stateDir, arguments: words))
      expected.insert(
        "\(values["--settings-dir"] ?? folder)/agents_settings_\(name).sh")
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
    if command != "remove-agent" { writes[index] = listed }
  }

  /// A removal names the agent the run added: its own principal, or its mailbox and role.
  private func removed(_ values: [String: String]) throws -> Channel {
    if let id = values["--principal"] {
      guard let store = values["--store"], !id.hasPrefix("<"),
        values["--token-file"] == "\(store)/agents/\(id).token", values["--mailbox"] == nil,
        values["--role"] == nil
      else { throw Self.invalid("has a commline removal that setup does not write") }
      return .commline(Principal(id: id, tokenFile: "\(store)/agents/\(id).token", store: store))
    }
    return .file(try seat(values, creates: false))
  }

  private func seat(_ values: [String: String], creates: Bool) throws -> FileSeat {
    guard let mailbox = values["--mailbox"], let role = values["--role"],
      values["--token-file"] == nil, values["--store"] == nil
    else { throw Self.invalid("has an agent that is neither on a file nor on commline") }
    return FileSeat(mailbox: mailbox, role: role, createsMailbox: creates)
  }

  /// A commline step holds placeholders only: a principal written into a plan is refused.
  private func bound(
    _ name: String, values: [String: String], creates: Bool, binds: inout [String: String]
  ) throws -> Principal {
    guard values["--principal"] == "<principal:\(name)>",
      values["--token-file"] == "<token:\(name)>", let store = values["--store"],
      values["--mailbox"] == nil, values["--role"] == nil, !creates
    else { throw Self.invalid("has a commline step that setup does not write") }
    guard let id = binds.removeValue(forKey: name) else {
      throw Self.invalid("needs --bind \(name)=<principal-id>")
    }
    return Principal(id: id, tokenFile: "\(store)/agents/\(id).token", store: store)
  }

  private var controls: CharacterSet { .controlCharacters }
}
