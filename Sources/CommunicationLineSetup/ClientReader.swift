import Foundation

/// Says, for each known client, whether this home has it and which user files it reads.
struct ClientReader {
  let home: URL
  let environment: [String: String]
  let files: any FileProbe

  func read(_ notes: inout Notes) -> [ClientFinding] {
    ClientPaths.all.map { client($0, notes: &notes) }
  }

  private func path(_ relative: String) -> String {
    home.appendingPathComponent(relative).path
  }

  private func client(_ paths: ClientPaths, notes: inout Notes) -> ClientFinding {
    let reader = InstructionFileReader(files: files)
    let found = paths.userFiles.compactMap {
      reader.read(path($0), scope: .user, notes: &notes)
    }
    let folder = notes.presence(of: path(paths.folder), using: files)
    let moved = environment[paths.mover]?.isEmpty == false
    if moved { notes.add(paths.mover, "is set, so this client may keep its files elsewhere") }
    let renamed = paths.renamingSettings.map { renames(path($0), notes: &notes) } ?? false
    let state: ClientFinding.State
    if moved || renamed || folder == nil {
      state = .unknown
    } else {
      state = folder == true ? .found : .notFound
    }
    return ClientFinding(id: paths.id, state: state, files: found)
  }

  /// True when the settings name the instruction file, or cannot be read to see whether they do.
  private func renames(_ settings: String, notes: inout Notes) -> Bool {
    guard notes.presence(of: settings, using: files) != false else { return false }
    do {
      let data = try files.contents(of: settings, limit: 1 << 20)
      guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
        notes.add(settings, "is not a JSON object, so the instruction file name is not known")
        return true
      }
      let context = root["context"] as? [String: Any]
      guard context?["fileName"] != nil || root["contextFileName"] != nil else { return false }
      notes.add(settings, "gives the instruction file another name")
      return true
    } catch {
      notes.add(settings, "\(error)")
      return true
    }
  }
}
