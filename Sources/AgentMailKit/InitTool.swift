import AgentMailShared
import Foundation

/// `mail-settings init`: makes the master file for a person who has none. It never replaces
/// anything: the new file is linked to its name, which fails when the name is taken.
enum InitTool {
  static func run(_ options: KitArguments, dependencies: KitDependencies) throws -> KitResult {
    let directory = options.settingsDir
    let store = MasterStore(
      directory: directory, writer: dependencies.writer, clock: dependencies.clock)
    let log = FlipsLog(directory: directory, clock: dependencies.clock)
    let entry = FlipEntry(
      tool: KitTool.settings.rawValue, agent: nil, family: nil, from: "absent", to: "created")
    do {
      try makeFolder(directory)
      let empty = Data(#"{"agents":{},"families":{},"version":1}"#.utf8 + [0x0A])
      if try createExclusively(store.masterPath, with: empty) {
        let missed = log.tryAppend(entry, result: "ok", failure: nil, before: nil, after: empty)
        return KitRender.warning(report(options, result: "created", path: store.masterPath), missed)
      }
      // Something has the name: it is only ever read.
      _ = try store.load()
      return report(options, result: "exists", path: store.masterPath)
    } catch let failure as KitFailure where failure.code.hasPrefix("master_") {
      if options.json {
        return KitRender.document(
          [
            "result": "refused", "master": store.masterPath,
            "refusal": ["code": failure.code, "message": failure.message],
          ], status: .refused)
      }
      return KitResult(
        stdout: "", stderr: "\(failure.description)\n", status: KitExit.refused.rawValue)
    }
  }

  private static func report(_ options: KitArguments, result: String, path: String) -> KitResult {
    if options.json {
      return KitRender.document(["result": result, "master": path, "refusal": NSNull()])
    }
    if result == "exists" { return KitRender.done("\(path) is already there: left as it is\n") }
    return KitRender.done(
      "wrote \(path)\nnext: mail-settings add-agent <name> --family <family> "
        + "--mailbox <path> --role <ROLE>\n")
  }

  /// A new folder is the caller's alone. One that is there must pass the check the facade applies,
  /// and its rights are not changed for the person.
  private static func makeFolder(_ path: String) throws {
    var info = stat()
    if lstat(path, &info) != 0, errno == ENOENT {
      do {
        try FileManager.default.createDirectory(
          atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
      } catch {
        throw KitFailure(code: "write_failed", message: "\(error)")
      }
      if mkdir(path, 0o700) == 0 {
        guard chmod(path, 0o700) == 0 else {
          throw KitFailure(code: "write_failed", message: "\(path): chmod (errno \(errno))")
        }
      } else if errno != EEXIST {
        throw KitFailure(code: "write_failed", message: "\(path): mkdir (errno \(errno))")
      }
    }
    do {
      try FileTrust.check(
        path: path, kind: .directory, label: "settings folder", callerID: getuid())
    } catch {
      throw KitFailure(code: "master_untrusted", message: "\(error)")
    }
  }

  /// `false` when the name is taken, whatever holds it.
  private static func createExclusively(_ path: String, with data: Data) throws -> Bool {
    let directory = (path as NSString).deletingLastPathComponent
    let temporary = "\(directory)/.agents_settings.\(getpid()).\(UUID().uuidString.prefix(8)).tmp"
    do {
      try AtomicFile.replace(path: temporary, with: data)
    } catch {
      throw KitFailure(code: "write_failed", message: "\(error)")
    }
    defer { unlink(temporary) }
    if link(temporary, path) == 0 { return true }
    guard errno == EEXIST else {
      throw KitFailure(code: "write_failed", message: "\(path): link (errno \(errno))")
    }
    return false
  }
}
