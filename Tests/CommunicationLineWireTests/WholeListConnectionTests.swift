import CommunicationLineWire
import Foundation
import Testing

/// The client's side of a list that the service answers page by page.
struct WholeListConnectionTests {
  private final class Pages: ServiceConnection, @unchecked Sendable {
    private var answers: [WireResponse]
    private(set) var asked: [WireRequest] = []

    init(_ answers: [WireResponse]) { self.answers = answers }

    func exchange(_ request: WireRequest) throws -> WireResponse {
      asked.append(request)
      return answers.isEmpty ? .success() : answers.removeFirst()
    }
  }

  private static func page(_ rows: [Int64], next: Int64?) -> WireResponse {
    var fields: [String: WireValue] = ["rules": .array(rows.map { .integer($0) })]
    if let next { fields["next"] = .integer(next) }
    return .success(.object(fields))
  }

  private let request = WireRequest(
    token: "t", operation: "start_rule.list", arguments: ["agent": .string("p")])

  @Test func test_thePages_arriveAsOneList() throws {
    let pages = Pages([Self.page([1, 2], next: 2), Self.page([3], next: nil)])

    let response = try WholeListConnection(pages).exchange(request)

    #expect(response == Self.page([1, 2, 3], next: nil), "one list, no cursor")
    #expect(
      pages.asked.map(\.arguments) == [
        ["agent": .string("p"), "after": .integer(0)],
        ["agent": .string("p"), "after": .integer(2)],
      ], "what was asked stays, and the cursor leads on")
  }

  /// A service of 0.4.0 ignores `after` and answers the whole list without a `next`.
  @Test func test_aServiceWithoutPages_isAskedOnce() throws {
    let pages = Pages([Self.page([1, 2], next: nil)])

    let response = try WholeListConnection(pages).exchange(request)

    #expect(response == Self.page([1, 2], next: nil), "its answer as it is")
    #expect(pages.asked.count == 1, "one request")
  }

  @Test func test_anotherOperation_passesUntouched() throws {
    let pages = Pages([.success()])
    let other = WireRequest(token: "t", operation: "inbox")

    _ = try WholeListConnection(pages).exchange(other)

    #expect(pages.asked == [other], "nothing is added to it")
  }

  @Test func test_aFailureOnALaterPage_isTheAnswer() throws {
    let refused = WireResponse.failure(code: .badRequest, message: "gone")
    let pages = Pages([Self.page([1], next: 1), refused])

    let response = try WholeListConnection(pages).exchange(request)

    #expect(response == refused, "never a part of the list as if it were all")
  }

  @Test func test_aCursorThatDoesNotMoveOn_isAnUnusableAnswer() {
    let pages = Pages([Self.page([1], next: 1), Self.page([2], next: 1)])

    #expect(throws: ServiceConnectionError.invalidResponse) {
      try WholeListConnection(pages).exchange(request)
    }
  }
}
