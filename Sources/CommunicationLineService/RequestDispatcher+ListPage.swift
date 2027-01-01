import CommunicationLineWire

extension RequestDispatcher {
  /// A client that names `after` reads the list page by page, each page within one frame; `next`
  /// is the id to ask after. One that names none, as before 0.5, gets the whole list as it did, so
  /// that it never takes a part of it for all of it.
  func listPage(
    _ key: String, _ rows: [(id: Int64, row: WireValue)], arguments: Arguments
  ) throws -> WireValue {
    guard let after = try arguments.optionalInteger("after") else {
      return .object([key: .array(rows.map(\.row))])
    }
    let rest = rows.drop { $0.id <= after }
    func page(_ count: Int) -> WireValue {
      let taken = rest.prefix(count)
      let next = taken.count < rest.count ? taken.last.map { WireValue.integer($0.id) } : nil
      return .object([key: .array(taken.map(\.row)), "next": next ?? .null])
    }
    // At least one row, so that the cursor always moves on.
    var fits = min(rest.count, 1)
    var tooMany = rest.count + 1
    while tooMany - fits > 1 {
      let middle = (fits + tooMany) / 2
      if try WireCoding.encode(WireResponse.success(page(middle))).count <= frameMaximum {
        fits = middle
      } else {
        tooMany = middle
      }
    }
    return page(fits)
  }
}
