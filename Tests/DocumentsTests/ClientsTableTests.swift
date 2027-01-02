import Foundation
import Testing

/// The public table of what was run with each client.
struct ClientsTableTests {
  /// The cells of each row of the table, which is the only table whose rows start with a client.
  private func rows() throws -> [[String]] {
    try Repository.text("docs/clients.md")
      .split(separator: "\n")
      .filter { $0.hasPrefix("| ") && !$0.hasPrefix("| Client ") && !$0.hasPrefix("| ---") }
      .map { $0.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) } }
  }

  @Test func test_everyCheckOfEveryClient_isOneOfTheThreeAnswers() throws {
    let rows = try rows()

    #expect(rows.count >= 7, "a row for each client that was tried")
    for row in rows {
      #expect(row.count == 10, "client, version, model, date, five checks and what to do: \(row)")
      for cell in row.dropFirst(4).prefix(5) {
        #expect(
          ["works", "does not", "not checked"].contains(cell), "\(row.first ?? ""): \(cell)")
      }
    }
  }

  @Test(arguments: ["README.md", "docs/agent-mail/hooks.md"])
  func test_theTable_isLinkedFrom(page: String) throws {
    let text = try Repository.text(page)

    #expect(text.contains("clients.md)"), "\(page) leads to the table of clients")
  }
}
