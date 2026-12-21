import Foundation

struct KitUsage: Error {
  let message: String
  init(_ message: String) { self.message = message }
}

/// The command line shared by the four tools: `--json`, `--settings-dir`, `--channel-timeout`,
/// the options a tool adds, and positional words. Anything else is a usage error.
struct KitArguments {
  var json = false
  var settingsDir: String
  /// The home folder of the environment, for the defaults of a tool.
  var home: String?
  var channelTimeoutSeconds = 5
  var values: [String: String] = [:]
  /// Options that may be given more than once.
  var lists: [String: [String]] = [:]
  var flags: Set<String> = []
  var positional: [String] = []

  static func parse(
    _ arguments: [String], environment: [String: String], valued: Set<String> = [],
    boolean: Set<String> = [], repeatable: Set<String> = []
  ) throws -> KitArguments {
    var settingsDir = environment["AGENT_MAIL_SETTINGS_DIR"].flatMap { $0.isEmpty ? nil : $0 }
    var parsed = KitArguments(settingsDir: "")
    var rest = arguments[...]
    while let word = rest.popFirst() {
      switch word {
      case "--json": parsed.json = true
      case "--settings-dir": settingsDir = try value(of: word, &rest)
      case "--channel-timeout":
        guard let seconds = Int(try value(of: word, &rest)), seconds >= 1 else {
          throw KitUsage("--channel-timeout needs a whole number of seconds, at least 1")
        }
        parsed.channelTimeoutSeconds = seconds
      case _ where repeatable.contains(word):
        parsed.lists[word, default: []].append(try value(of: word, &rest))
      case _ where valued.contains(word): parsed.values[word] = try value(of: word, &rest)
      case _ where boolean.contains(word): parsed.flags.insert(word)
      case _ where word.hasPrefix("--"): throw KitUsage("unknown option \(word)")
      default: parsed.positional.append(word)
      }
    }
    parsed.home = environment["HOME"].flatMap { $0.isEmpty ? nil : $0 }
    if settingsDir == nil, let home = parsed.home {
      settingsDir = "\(home)/.config/agent-mail"
    }
    guard let settingsDir else {
      throw KitUsage("no settings folder: give --settings-dir or set HOME")
    }
    parsed.settingsDir = settingsDir
    return parsed
  }

  private static func value(of option: String, _ rest: inout ArraySlice<String>) throws -> String {
    guard let value = rest.popFirst(), !value.hasPrefix("--") else {
      throw KitUsage("\(option) needs a value")
    }
    return value
  }
}

enum KitRender {
  static func done(_ text: String) -> KitResult {
    KitResult(stdout: text, stderr: "", status: KitExit.done.rawValue)
  }

  static func document(_ fields: [String: Any], status: KitExit = .done) -> KitResult {
    var all = fields
    all["version"] = 1
    guard let text = encode(all) else { return encodingFailure() }
    return KitResult(stdout: text, stderr: "", status: status.rawValue)
  }

  static func failure(
    code: String, message: String, json: Bool, status: KitExit = .failed
  ) -> KitResult {
    if json, let text = encode(["error": ["code": code, "message": message]]) {
      return KitResult(stdout: "", stderr: text, status: status.rawValue)
    }
    return KitResult(stdout: "", stderr: "\(code): \(message)\n", status: status.rawValue)
  }

  static func usage(_ tool: KitTool, _ message: String, json: Bool) -> KitResult {
    failure(code: "usage", message: "\(tool.rawValue): \(message)", json: json, status: .usage)
  }

  /// The result with a warning line added to standard error.
  static func warning(_ result: KitResult, _ warning: String?) -> KitResult {
    guard let warning else { return result }
    return KitResult(
      stdout: result.stdout, stderr: result.stderr + "warning: \(warning)\n",
      status: result.status)
  }

  /// `nil` when the object is not valid JSON; never an empty line standing in for a document.
  static func encode(_ object: [String: Any]) -> String? {
    guard JSONSerialization.isValidJSONObject(object),
      let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    else { return nil }
    return String(decoding: data, as: UTF8.self) + "\n"
  }

  static func encodingFailure() -> KitResult {
    KitResult(
      stdout: "", stderr: "encode_failed: the JSON document could not be encoded\n",
      status: KitExit.failed.rawValue)
  }
}
