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

  static func check(_ arguments: [String]) throws {
    // A word that is the value of a role option names a role, not a command.
    let words = Set(
      arguments.indices.filter { $0 == 0 || !arguments[$0 - 1].hasSuffix("role") }
        .map { arguments[$0] })
    if words.contains("install") || words.contains("uninstall")
      || words.isSuperset(of: ["owner", "recover"])
    {
      throw Refusal(
        arguments: arguments, reason: "it acts on launchd; test it in process with a fake")
    }
    guard
      words.isSuperset(of: ["agent", "add"]) || words.isSuperset(of: ["family", "migrate"])
    else { return }
    let homes = homeValues(in: arguments)
    guard !homes.isEmpty, homes.allSatisfy(isTemporary) else {
      throw Refusal(
        arguments: arguments, reason: "it needs --home with a folder under the temporary directory")
    }
  }

  private static func homeValues(in arguments: [String]) -> [String] {
    arguments.indices.compactMap { index in
      if arguments[index] == "--home" {
        return index + 1 < arguments.count ? arguments[index + 1] : ""
      }
      guard arguments[index].hasPrefix("--home=") else { return nil }
      return String(arguments[index].dropFirst("--home=".count))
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
