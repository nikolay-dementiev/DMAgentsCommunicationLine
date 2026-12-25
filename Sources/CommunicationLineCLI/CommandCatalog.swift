import CommunicationLineWire
import Foundation

/// How a successful answer is shown in text mode.
enum Presentation: Sendable {
  case acknowledged
  case messageID
  case token
  case outcome
  case inbox
  case message
  case principal
  case principals
  case rules
  case grants
  case startRules
  case setting
  case grantID
  case activity
  case health
  case cleanup
  /// `events`: lines written as they come, so there is no document to render.
  case eventStream
  case caller
  case settingList
  case settingAudit
}

/// One command: its words, positionals, options and the request it makes.
struct Command: Sendable {
  let spec: CommandSpec
  let operation: String
  let needsToken: Bool
  let presentation: Presentation
  let arguments: @Sendable (Invocation, [String]) throws -> [String: WireValue]

  var words: [String] { spec.words }
}

enum CommandCatalog {
  static let all: [Command] = agentCommands + ownerCommands

  /// The command named by the leading words, and the words left over as positionals.
  static func find(in words: [String]) -> (Command, [String])? {
    guard let (spec, positionals) = CommandSpecs.find(in: words),
      let command = all.first(where: { $0.spec == spec })
    else { return nil }
    return (command, positionals)
  }

  // MARK: - Helpers

  static func required(_ invocation: Invocation, _ name: String) throws -> String {
    guard let value = invocation.single(name) else { throw UsageError("--\(name) is required") }
    return value
  }

  static func integer(_ text: String, _ what: String, minimum: Int64 = 0) throws -> Int64 {
    guard let value = Int64(text), value >= minimum else {
      throw UsageError("\(what) must be a whole number of at least \(minimum)")
    }
    return value
  }

  /// The first of `names` that was given. `CommandSpec.exactlyOneOf` has already refused a command
  /// line that gives none or several, so a name is always found.
  static func chosen(_ invocation: Invocation, _ names: [String]) -> String {
    names.first { invocation.has($0) } ?? names[0]
  }
}
