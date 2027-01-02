/// The command line is wrong. The text says how; nothing was sent.
struct UsageError: Error, Equatable {
  let message: String

  init(_ message: String) { self.message = message }
}

/// A command line split into its words and options, before any command is looked up.
///
/// Which options take a value and which are flags comes from the command catalog. A fault in the
/// options is kept in `problem` and thrown by the caller, so that a request for help is answered even
/// when the rest of the command line is wrong.
struct Invocation: Sendable {
  private static let declared = CommandSpecs.globalOptions + CommandSpecs.all.flatMap(\.options)
  static let valueOptions = Set(declared.filter(\.takesValue).map(\.name))
  static let flagOptions = Set(declared.filter { !$0.takesValue }.map(\.name))

  private(set) var words: [String] = []
  private(set) var values: [String: [String]] = [:]
  private(set) var flags: Set<String> = []
  /// Whether `--help` or `-h` was given where it is an option and not the value of one.
  private(set) var helpRequested = false
  /// The first fault of the options, if any.
  private(set) var problem: UsageError?
  /// Whether a token was given as an argument. It is refused even when help is asked for, because
  /// the secret would otherwise be taken for a word and printed back.
  private(set) var tokenGiven = false
  /// Whether `--json` was given as an option, with a value or without. As the value of another
  /// option it is not the flag.
  private(set) var jsonAsked = false

  init(arguments: [String]) {
    var index = 0
    while index < arguments.count {
      let argument = arguments[index]
      index += 1
      if argument == "-h" {
        helpRequested = true
        continue
      }
      guard argument.hasPrefix("--") else {
        words.append(argument)
        continue
      }
      let body = String(argument.dropFirst(2))
      let name = String(body.prefix { $0 != "=" })
      let inline = body.contains("=") ? String(body.drop { $0 != "=" }.dropFirst()) : nil
      if name == "help" && inline == nil {
        helpRequested = true
      } else if name == "token" {
        tokenGiven = true
        refuse("a token is never taken from an argument: use --token-file <path> or standard input")
      } else if Self.flagOptions.contains(name) {
        if name == "json" { jsonAsked = true }
        if inline == nil { flags.insert(name) } else { refuse("--\(name) takes no value") }
      } else if Self.valueOptions.contains(name) {
        if let inline {
          take(inline, for: name)
        } else if index < arguments.count {
          take(arguments[index], for: name)
          index += 1
        } else {
          refuse("--\(name) needs a value")
        }
      } else {
        refuse("unknown option --\(name)")
      }
    }
  }

  func requireValidOptions() throws {
    if let problem { throw problem }
  }

  /// An empty home, as a path, would be the folder the command happens to run in, and so would a
  /// relative one. `~` is not expanded here: it is a relative path as far as the program can tell.
  private mutating func take(_ value: String, for name: String) {
    if name == "home" {
      if value.allSatisfy(\.isWhitespace) {
        refuse("--home must not be empty")
      } else if !value.hasPrefix("/") {
        refuse("--home must be an absolute path")
      }
    }
    if ["projects", "mailbox", "answers", "out"].contains(name), !value.hasPrefix("/") {
      refuse("--\(name) must be an absolute path")
    }
    // The last one would win, and replace the key a rule allowing this command by its first words
    // has fixed.
    if name == "token-file" && values[name] != nil {
      refuse("--token-file is given twice")
    }
    values[name, default: []].append(value)
  }

  private mutating func refuse(_ message: String) {
    if problem == nil { problem = UsageError(message) }
  }

  var optionNames: Set<String> { Set(values.keys).union(flags) }

  func single(_ name: String) -> String? { values[name]?.last }

  func all(_ name: String) -> [String] { values[name] ?? [] }

  func has(_ name: String) -> Bool { values[name] != nil || flags.contains(name) }
}
