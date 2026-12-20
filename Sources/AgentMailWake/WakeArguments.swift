import AgentMailWakeState
import Foundation

struct WakeUsage: Error {
  let message: String
  init(_ message: String) { self.message = message }
}

enum PauseTarget: Equatable {
  case all
  case family(String)
  case agent(String, family: String?)
}

enum WakeCommand: Equatable {
  case run
  case status(json: Bool)
  case notifyTest
  case pause(PauseTarget, PauseLength)
  case resume(PauseTarget)
  case detail(NotificationDetail)
}

enum PauseLength: Equatable {
  case forever
  case seconds(TimeInterval)
}

/// The command line of `mail-wake`. Every option is spelled out; anything else is a usage error,
/// so that a typo can never pause more than was meant.
enum WakeArguments {
  static let usage = """
    usage: mail-wake run
           mail-wake status [--json]
           mail-wake pause (--all | --family F | --agent NAME [--family F]) (--for 30m|2h|1d | --forever)
           mail-wake resume (--all | --family F | --agent NAME [--family F])
           mail-wake detail names|minimal
           mail-wake notify-test

    """

  /// Longest pause given as a length; longer is `--forever`.
  static let longestPause: TimeInterval = 365 * 86_400

  static func parse(_ arguments: [String]) throws -> WakeCommand {
    guard let word = arguments.first else { throw WakeUsage("a command is needed") }
    let rest = Array(arguments.dropFirst())
    switch word {
    case "run":
      try none(rest, word)
      return .run
    case "notify-test":
      try none(rest, word)
      return .notifyTest
    case "status":
      guard rest.isEmpty || rest == ["--json"] else {
        throw WakeUsage("status takes --json at most")
      }
      return .status(json: !rest.isEmpty)
    case "detail":
      guard rest.count == 1, let detail = NotificationDetail(rawValue: rest[0]) else {
        throw WakeUsage("detail is names or minimal")
      }
      return .detail(detail)
    case "pause":
      let parsed = try options(
        rest, allowing: ["--all", "--family", "--agent", "--for", "--forever"])
      return .pause(try target(parsed), try length(parsed))
    case "resume":
      let parsed = try options(rest, allowing: ["--all", "--family", "--agent"])
      return .resume(try target(parsed))
    default:
      throw WakeUsage("unknown command \(word)")
    }
  }

  private static func none(_ rest: [String], _ word: String) throws {
    guard rest.isEmpty else { throw WakeUsage("\(word) takes no arguments") }
  }

  private static func options(_ rest: [String], allowing allowed: Set<String>) throws
    -> [String: String?]
  {
    var result: [String: String?] = [:]
    var queue = rest[...]
    while let option = queue.popFirst() {
      guard allowed.contains(option) else { throw WakeUsage("unknown option \(option)") }
      guard result[option] == nil else { throw WakeUsage("\(option) is given twice") }
      if ["--all", "--forever"].contains(option) {
        result[option] = .some(nil)
        continue
      }
      guard let value = queue.popFirst(), !value.hasPrefix("--"), !value.isEmpty else {
        throw WakeUsage("\(option) needs a value")
      }
      result[option] = value
    }
    return result
  }

  private static func target(_ options: [String: String?]) throws -> PauseTarget {
    let all = options["--all"] != nil
    let family = options["--family"] ?? nil
    let agent = options["--agent"] ?? nil
    switch (all, family, agent) {
    case (true, nil, nil): return .all
    case (false, let family?, nil): return .family(family)
    case (false, let family, let agent?): return .agent(agent, family: family)
    case (true, _, _): throw WakeUsage("--all stands alone")
    default: throw WakeUsage("say what: --all, --family F or --agent NAME")
    }
  }

  private static func length(_ options: [String: String?]) throws -> PauseLength {
    let forever = options["--forever"] != nil
    let given = options["--for"] ?? nil
    switch (forever, given) {
    case (true, nil): return .forever
    case (false, let text?): return .seconds(try duration(text))
    case (true, _?): throw WakeUsage("--for and --forever exclude each other")
    default: throw WakeUsage("a pause needs --for <length> or --forever")
    }
  }

  static func duration(_ text: String) throws -> TimeInterval {
    guard let unit = text.last, let count = Int(text.dropLast()), count >= 1 else {
      throw WakeUsage("a length is a whole number and m, h or d: 30m, 2h, 1d")
    }
    let factor: Int
    switch unit {
    case "m": factor = 60
    case "h": factor = 3600
    case "d": factor = 86_400
    default: throw WakeUsage("a length is a whole number and m, h or d: 30m, 2h, 1d")
    }
    let (seconds, overflow) = count.multipliedReportingOverflow(by: factor)
    guard !overflow, TimeInterval(seconds) <= longestPause else {
      throw WakeUsage("a pause of more than a year is --forever")
    }
    return TimeInterval(seconds)
  }
}
