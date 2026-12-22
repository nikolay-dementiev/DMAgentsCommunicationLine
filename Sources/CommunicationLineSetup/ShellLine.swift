import Foundation

/// A command a person can paste: built from its words, each quoted only where a shell would
/// split or read it.
enum ShellLine {
  private static let plain = CharacterSet(
    charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_./=:@,-")

  static func of(_ words: [String]) -> String {
    words.map { word in
      !word.isEmpty && word.unicodeScalars.allSatisfy(plain.contains) ? word : HookLink.word(word)
    }.joined(separator: " ")
  }
}
