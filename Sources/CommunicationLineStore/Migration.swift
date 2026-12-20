/// One numbered schema step. The statements of a migration run in a single transaction together with
/// the update of the schema version.
public struct Migration: Equatable, Sendable {
  public let version: Int
  public let statements: [String]
  /// The columns, in order, that this step leaves in a table. The store checks them each time it
  /// opens the file, so a file that carries this version number but was made by an earlier form of
  /// the step (a development build) is refused instead of half working.
  public let expectedColumns: [String: [String]]

  public init(version: Int, statements: [String], expectedColumns: [String: [String]] = [:]) {
    self.version = version
    self.statements = statements
    self.expectedColumns = expectedColumns
  }
}
