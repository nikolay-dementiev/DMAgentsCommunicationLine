import Foundation

/// The lines of `wake.json` as far as setup needs them: which agent a client folder is bound to.
/// `mail-hook` writes the file; setup only reads it.
struct WakeBindings: Equatable {
  struct Line: Equatable {
    let client: String
    let folder: String
    let name: String
  }

  let lines: [Line]

  static func url(home: URL) -> URL {
    home.appendingPathComponent(".config/agent-mail/wake.json")
  }

  static func read(home: URL, files: any FileProbe) throws -> WakeBindings {
    let path = url(home: home).path
    guard files.kind(of: path) != .absent else { return WakeBindings(lines: []) }
    let data = try files.contents(of: path, limit: 1 << 20)
    guard let document = JSONSpans.value(data) as? [String: Any],
      let agents = document["agents"] as? [[String: Any]]
    else { throw ApplyRefused(code: "hook_bindings_unreadable", reason: "\(path) cannot be read") }
    return WakeBindings(
      lines: try agents.map { entry in
        let agent = (entry["commline"] ?? entry["facade"]) as? [String: Any]
        guard let client = entry["client"] as? String, let folder = entry["folder"] as? String,
          let name = agent?["name"] as? String
        else {
          throw ApplyRefused(code: "hook_bindings_unreadable", reason: "\(path) has a broken line")
        }
        return Line(client: client, folder: folder, name: name)
      })
  }
}
