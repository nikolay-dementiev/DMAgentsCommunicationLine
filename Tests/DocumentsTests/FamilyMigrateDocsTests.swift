import Foundation
import Testing

/// The statuses of `family migrate` that the page of the command lists.
struct FamilyMigrateDocsTests {
  @Test func test_theTableOfFamilyMigrate_namesEveryStatusTheCommandCanExitWith() throws {
    let text = try Repository.text("docs/cli.md")
    let section = try #require(
      text.components(separatedBy: "## Family migrate").dropFirst().first?
        .components(separatedBy: "### The plan file").first,
      "the section is found")
    let rows = section.split(separator: "\n").filter { $0.hasPrefix("| ") }
    let numbers = rows.compactMap {
      Int($0.split(separator: "|").first?.trimmingCharacters(in: .whitespaces) ?? "")
    }

    #expect(
      numbers == [0, 1, 2, 3, 4, 5, 6, 7, 8, 10],
      "one row each; 3 to 8 are not folded into a range: \(numbers)")
  }
}
