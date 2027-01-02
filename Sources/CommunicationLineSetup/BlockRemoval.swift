import Foundation

/// What taking the added section out of a file means for the bytes that are there now.
enum BlockRemoval: Equatable {
  /// There is nothing of ours in the file.
  case nothing
  /// The file was made by the run and nobody edited it.
  case delete
  case replace(Data)
  /// Our marker is there, but not the section as it was written.
  case keep

  static func of(_ current: Data, intent: LinkJournal.Intent, done: Bool) -> BlockRemoval {
    if PlanSteps.hex(current) == intent.after {
      if intent.before == "absent" { return .delete }
      let rest = current.dropLast(intent.added.count)
      if PlanSteps.hex(Data(rest)) == intent.before { return .replace(Data(rest)) }
      // A section that was replaced later need not be the last thing in the file: it is cut
      // where it stands.
    }
    // Without its done line the write may never have happened: a section that is there in
    // another file than the run would have left is not proven to be the run's.
    if !done {
      return current.range(of: Data(MailBlock.begin.utf8)) == nil ? .nothing : .keep
    }
    // The person edited the file: only our section goes, and only when it is there once, whole.
    var lead = 0
    while lead < intent.added.count,
      [10, 13].contains(intent.added[intent.added.startIndex + lead])
    {
      lead += 1
    }
    let block = Data(intent.added.dropFirst(lead))
    var found: [Range<Data.Index>] = []
    var from = current.startIndex
    while let range = current.range(of: block, in: from..<current.endIndex) {
      found.append(range)
      from = range.upperBound
    }
    guard found.count == 1, let range = found.first else {
      return current.range(of: Data(MailBlock.begin.utf8)) == nil ? .nothing : .keep
    }
    // The blank line that was put before the section goes with it.
    let separator = Data(intent.added.prefix(lead))
    var start = range.lowerBound
    if current[..<start].suffix(separator.count) == separator, start - separator.count > 0 {
      start -= separator.count
    }
    var rest = Data(current[..<start])
    let after = current[range.upperBound...]
    // Cutting must not join a line of the person to the next one.
    if !after.isEmpty, let last = rest.last, last != 10 {
      rest.append(contentsOf: block.contains(13) ? Data([13, 10]) : Data([10]))
    }
    rest.append(after)
    return .replace(rest)
  }
}
