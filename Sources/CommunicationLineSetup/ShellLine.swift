import Foundation

/// A command a person can paste: built from its words, each quoted only where a shell would
/// split or read it.
public enum ShellLine {
  private static let plain = CharacterSet(
    charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_./=:@,-")

  /// What a command of a person needs to act on `home`: nothing when it is their own, which
  /// `home` then is not given for.
  static func home(_ home: URL?) -> String {
    home.map { " " + of(["--home", $0.path]) } ?? ""
  }

  public static func of(_ words: [String]) -> String {
    words.map { word in
      !word.isEmpty && word.unicodeScalars.allSatisfy(plain.contains) ? word : HookLink.word(word)
    }.joined(separator: " ")
  }
}
