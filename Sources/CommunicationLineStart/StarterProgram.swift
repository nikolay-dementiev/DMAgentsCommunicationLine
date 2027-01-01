import CommunicationLineApplication
import CommunicationLineDomain
import Darwin
import Foundation

/// What `commline-starter` does, apart from its signals.
public enum StarterProgram {
  /// What the program is given by the machine around it.
  public struct Surroundings {
    let processes: any ProcessInspecting
    let programPath: String
    let isCancelled: () -> Bool
    let pause: (TimeInterval) -> Void
    let output: (String) -> Void
    let complain: (String) -> Void

    public init(
      processes: any ProcessInspecting, programPath: String,
      isCancelled: @escaping () -> Bool, pause: @escaping (TimeInterval) -> Void,
      output: @escaping (String) -> Void, complain: @escaping (String) -> Void
    ) {
      self.processes = processes
      self.programPath = programPath
      self.isCancelled = isCancelled
      self.pause = pause
      self.output = output
      self.complain = complain
    }
  }

  public static let tokenName = "starter.token"
  private static let usage = "usage: commline-starter run <store folder> | --version"

  public static func run(arguments: [String], surroundings: Surroundings) -> Int32 {
    if arguments == ["--version"] {
      surroundings.output(ProductVersion.current)
      return 0
    }
    guard arguments.count == 2, arguments[0] == "run" else {
      surroundings.complain(usage)
      return 64
    }
    do {
      return try serve(URL(fileURLWithPath: arguments[1], isDirectory: true), surroundings)
    } catch {
      surroundings.complain("commline-starter: cannot start: \(error)")
      return 1
    }
  }

  private static func serve(_ store: URL, _ surroundings: Surroundings) throws -> Int32 {
    let token = try readToken(in: store)
    let watch = ProgramWatch(path: surroundings.programPath)
    var log: (any StartLogging)?
    let runner = try StartRunner.open(
      storeFolder: store, token: token, complain: surroundings.complain
    ) { opened in
      log = opened
      return WakeStarter(
        consents: ConsentStore(storeFolder: store), sessions: SessionFiles(storeFolder: store),
        processes: surroundings.processes,
        poster: SocketInboxPoster(processes: surroundings.processes), log: opened)
    }
    guard let runner else {
      surroundings.complain("commline-starter: another starter works on this store")
      return 0
    }
    var warned = false
    runner.run(
      until: {
        if surroundings.isCancelled() { return true }
        switch watch.check() {
        case .same: return false
        case .replaced: return true
        case .untrusted:
          if !warned {
            warned = true
            log?.note("program_untrusted", agent: nil, start: nil)
          }
          return false
        }
      }, pause: surroundings.pause)
    return 0
  }

  private static func readToken(in store: URL) throws -> String {
    let path = store.appendingPathComponent(StartFolder.name, isDirectory: true)
      .appendingPathComponent(tokenName).path
    let descriptor = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard descriptor >= 0 else { throw StartFileError("open", path, errno) }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var status = stat()
    guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
      status.st_uid == geteuid(), status.st_mode & 0o077 == 0
    else { throw StartFileError("trust", path, EPERM) }
    let data = try handle.read(upToCount: 4096) ?? Data()
    let token = String(decoding: data, as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !token.isEmpty else { throw StartFileError("read", path, EFTYPE) }
    return token
  }
}

/// Tells whether the file of this program is still the one that was started.
private struct ProgramWatch {
  enum Change { case same, replaced, untrusted }

  private let path: String
  private let first: [Int64]?

  init(path: String) {
    self.path = path
    first = Self.look(at: path)?.identity
  }

  func check() -> Change {
    guard let now = Self.look(at: path) else { return .untrusted }
    if now.identity == first { return .same }
    return now.trusted ? .replaced : .untrusted
  }

  /// Trusted is a plain program of this account or of the system that nobody else may write.
  private static func look(at path: String) -> (identity: [Int64], trusted: Bool)? {
    var status = stat()
    guard lstat(path, &status) == 0 else { return nil }
    let identity = [
      Int64(status.st_dev), Int64(status.st_ino), Int64(status.st_size),
      Int64(status.st_mtimespec.tv_sec), Int64(status.st_mtimespec.tv_nsec),
    ]
    let trusted =
      status.st_mode & S_IFMT == S_IFREG && (status.st_uid == geteuid() || status.st_uid == 0)
      && status.st_mode & 0o022 == 0 && status.st_mode & S_IXUSR != 0
    return (identity, trusted)
  }
}
