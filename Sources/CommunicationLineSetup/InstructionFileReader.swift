import Foundation

/// Reads one instruction file: its size and whether setup already wrote its block there.
struct InstructionFileReader {
  static let blockMarker = "<!-- commline-mail:begin -->"
  private static let limit = 1 << 20

  let files: any FileProbe

  /// Nil when there is no file, or when it cannot be read, which is then listed.
  func read(
    _ path: String, scope: InstructionFile.Scope, inGitRepository: Bool = false,
    notes: inout Notes
  ) -> InstructionFile? {
    guard notes.presence(of: path, using: files) == true else { return nil }
    do {
      let data = try files.contents(of: path, limit: Self.limit)
      return InstructionFile(
        path: path, scope: scope, bytes: data.count,
        hasMailBlock: data.range(of: Data(Self.blockMarker.utf8)) != nil,
        inGitRepository: inGitRepository)
    } catch {
      notes.add(path, "\(error)")
      return nil
    }
  }
}
