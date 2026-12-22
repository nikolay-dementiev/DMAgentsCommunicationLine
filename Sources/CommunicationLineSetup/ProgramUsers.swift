import CommunicationLineInstall
import Foundation

/// What still names the installed programs, so that uninstalling them would break it.
struct ProgramUsers {
  let home: URL
  let files: any FileProbe

  private static let limit = 1 << 20

  /// The client files that can run a program when a turn ends, in the home and in `folders`.
  private func settingsFiles(_ folders: [String]) -> [String] {
    let user = [
      ".claude/settings.json", ".claude/settings.local.json", ".codex/hooks.json",
      ".codex/config.toml", ".copilot/config.json", ".qwen/settings.json", ".gemini/settings.json",
    ].map { home.appendingPathComponent($0).path }
    let project = folders.flatMap { folder in
      [".claude/settings.json", ".claude/settings.local.json"].map { folder + "/" + $0 }
    }
    return user + project
  }

  /// Each path that keeps the programs. A file that cannot be read keeps them too.
  func naming(folders: [String]) -> [String] {
    var found: [String] = []
    let wake = home.appendingPathComponent(".config/agent-mail/wake.json").path
    if files.kind(of: wake) != .absent, hasBindings(wake) { found.append(wake) }
    for path in settingsFiles(folders) where files.kind(of: path) != .absent {
      guard let data = read(path) else {
        found.append(path)
        continue
      }
      if data.range(of: Data("mail-hook".utf8)) != nil { found.append(path) }
    }
    return found
  }

  private func hasBindings(_ path: String) -> Bool {
    guard let data = read(path),
      let document = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      let agents = document["agents"] as? [Any]
    else { return true }
    return !agents.isEmpty
  }

  private func read(_ path: String) -> Data? {
    do {
      return try files.contents(of: path, limit: Self.limit)
    } catch {
      return nil
    }
  }
}
