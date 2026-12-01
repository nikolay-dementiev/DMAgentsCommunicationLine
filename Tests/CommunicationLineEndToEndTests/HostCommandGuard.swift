import Foundation

/// Refuses to start a program with a command line that acts on the host, unless that command is
/// kept in a temporary folder. The built `commline` takes the home folder of the account, which does
/// not follow `HOME`, so no environment a test sets can contain such a command.
///
/// It reads the words loosely and refuses when in doubt: a false refusal fails one test, a false
/// start replaces the installed service of whoever runs the tests.
enum HostCommandGuard {
  struct Refusal: Error, CustomStringConvertible {
    let arguments: [String]
    let reason: String

    var description: String { "the test would not start \(arguments): \(reason)" }
  }

  /// The options that take no value. Any other option may take the next argument as its value.
  private static let flags: Set<String> = ["--delete-data", "--dry-run", "--help", "--json"]

  static func check(_ arguments: [String]) throws {
    // A command that acts on launchd is refused wherever its words stand.
    let all = Set(arguments)
    if all.contains("install") || all.contains("uninstall")
      || all.isSuperset(of: ["owner", "recover"])
    {
      throw Refusal(
        arguments: arguments, reason: "it acts on launchd; test it in process with a fake")
    }
    // A word that is the value of a role option names a role, as in `--from-role agent`.
    let words = Set(
      arguments.indices.filter { $0 == 0 || !isRoleOption(arguments[$0 - 1]) }
        .map { arguments[$0] })
    guard
      words.isSuperset(of: ["agent", "add"]) || words.isSuperset(of: ["family", "migrate"])
    else { return }
    let homes = homeValues(in: arguments)
    guard !homes.isEmpty, homes.allSatisfy(isTemporary) else {
      throw Refusal(
        arguments: arguments, reason: "it needs --home with a folder under the temporary directory")
    }
  }

  private static func isRoleOption(_ argument: String) -> Bool {
    argument.hasPrefix("--") && argument.hasSuffix("role")
  }

  private static func mayTakeAValue(_ argument: String) -> Bool {
    argument.hasPrefix("--") && !argument.contains("=") && !flags.contains(argument)
  }

  /// One entry for every `--home` word. It is empty, so never temporary, when the folder is missing
  /// or when the command line may read the word as the value of the option before it.
  private static func homeValues(in arguments: [String]) -> [String] {
    arguments.indices.compactMap { index in
      let argument = arguments[index]
      guard argument == "--home" || argument.hasPrefix("--home=") else { return nil }
      if index > 0, mayTakeAValue(arguments[index - 1]) { return "" }
      guard argument == "--home" else { return String(argument.dropFirst("--home=".count)) }
      return index + 1 < arguments.count ? arguments[index + 1] : ""
    }
  }

  private static func isTemporary(_ folder: String) -> Bool {
    // `..` could climb out of the temporary directory after the prefix matched.
    guard !folder.split(separator: "/").contains("..") else { return false }
    let own = NSTemporaryDirectory()
    return ["/tmp/", "/private/tmp/", own.hasSuffix("/") ? own : own + "/"].contains {
      folder.hasPrefix($0) && folder.count > $0.count
    }
  }
}
