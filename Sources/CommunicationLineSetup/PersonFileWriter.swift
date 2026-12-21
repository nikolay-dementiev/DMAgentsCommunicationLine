import Foundation

/// The one way setup writes a file of the person.
public struct PersonFileWriter: Sendable {
  public enum Failure: Error, Equatable {
    /// The file is not what was read, and it was left as it is.
    case changed(String)
    case unwritable(String, String)
  }

  private let exchange: @Sendable (String, String) -> Int32

  /// `exchange` swaps two files in one step and returns 0 or an error number.
  public init(exchange: @escaping @Sendable (String, String) -> Int32 = Self.swap) {
    self.exchange = exchange
  }

  public static let swap: @Sendable (String, String) -> Int32 = { _, _ in 0 }

  /// Puts `data` where `expected` was read from; nil means there was no file.
  public func write(_ data: Data, to path: String, over expected: Data?, temporary: String) throws {}
}
