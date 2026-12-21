import Foundation

/// Follows no link anywhere below the folders discovery was asked to look in, so that nothing
/// outside them is read through one. The folders themselves may be reached through links.
struct RootedProbe: FileProbe {
  let base: any FileProbe
  let roots: [String]

  func kind(of path: String) -> FileKind {
    guard let root = roots.filter({ path.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count })
    else { return base.kind(of: path) }
    var current = root
    for name in path.dropFirst(root.count).split(separator: "/") {
      current += "/" + name
      let kind = base.kind(of: current)
      if kind != .folder { return kind == .link || current == path ? kind : .absent }
    }
    return .folder
  }

  func contents(of path: String, limit: Int) throws -> Data {
    guard kind(of: path) != .link else {
      throw ProbeFailure(description: "is behind a link, which is not followed")
    }
    return try base.contents(of: path, limit: limit)
  }

  func entries(of path: String) throws -> [String] { try base.entries(of: path) }
}
