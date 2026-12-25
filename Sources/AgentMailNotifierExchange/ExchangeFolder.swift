import Darwin
import Foundation

/// Where the notification program and its files live under a home.
public struct NotifierPaths: Equatable, Sendable {
  public let home: String

  public init(home: String) { self.home = home }

  public var folder: String { "\(home)/Library/Application Support/agent-mail/notifier" }
  public var app: String { "\(folder)/commline.app" }
  public var exchange: String { "\(folder)/exchange" }
}

public enum ExchangeError: Error, Equatable {
  /// Something is not what only this user could have made.
  case untrusted(String)
  case failed(String, code: Int32)
}

/// A folder of small documents that only its owner can read. Nothing in it is trusted for being
/// there: the folder and each file are checked before every use.
public struct ExchangeFolder: Sendable {
  public static let sizeCap = 65_536
  public static let settingsName = "settings.json"
  public static let windowName = "window.json"
  private static let requestSuffix = ".request.json"
  private static let resultSuffix = ".result.json"
  private static let claimedSuffix = ".claimed"
  private static let stagedSuffix = ".new"
  private static let sweepAge: TimeInterval = 10 * 60

  public let path: String

  public init(path: String) { self.path = path }

  public static func requestName(_ id: UUID) -> String { id.uuidString + requestSuffix }
  public static func resultName(_ id: UUID) -> String { id.uuidString + resultSuffix }

  /// The folder around the exchange and the exchange itself, each private to this user.
  public func create() throws {
    for folder in [parent, path] {
      do {
        try FileManager.default.createDirectory(
          atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      } catch {
        throw ExchangeError.failed("create \(folder): \(error)", code: 0)
      }
    }
    try check()
  }

  public func write(_ document: some Encodable, to name: String) throws {
    try check()
    let target = try file(name)
    let data = try JSONEncoder().encode(document)
    let staged = "\(path)/.\(UUID().uuidString)\(Self.stagedSuffix)"
    let descriptor = open(staged, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw ExchangeError.failed("create \(name)", code: errno) }
    defer { close(descriptor) }
    var complete = false
    defer { if !complete { unlink(staged) } }
    guard fchmod(descriptor, 0o600) == 0 else { throw ExchangeError.failed("chmod", code: errno) }
    try data.withUnsafeBytes { buffer in
      var offset = 0
      while offset < buffer.count, let base = buffer.baseAddress {
        let written = Darwin.write(descriptor, base + offset, buffer.count - offset)
        if written < 0 {
          if errno == EINTR { continue }
          throw ExchangeError.failed("write \(name)", code: errno)
        }
        offset += written
      }
    }
    guard rename(staged, target) == 0 else {
      throw ExchangeError.failed("place \(name)", code: errno)
    }
    complete = true
  }

  public func read<Document: Decodable>(_ type: Document.Type, from name: String) throws -> Document
  {
    try check()
    let descriptor = open(try file(name), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else {
      if errno == ELOOP { throw ExchangeError.untrusted("\(name) is a link") }
      throw ExchangeError.failed("open \(name)", code: errno)
    }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0 else { throw ExchangeError.failed("stat", code: errno) }
    guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_mode & 0o077 == 0
    else { throw ExchangeError.untrusted("\(name) is not a private file of this user") }
    guard info.st_size <= Self.sizeCap else {
      throw ExchangeError.untrusted("\(name) is too large")
    }
    var data = Data()
    var chunk = [UInt8](repeating: 0, count: 4_096)
    while data.count <= Self.sizeCap {
      let count = Darwin.read(descriptor, &chunk, chunk.count)
      if count == 0 { break }
      if count < 0 {
        if errno == EINTR { continue }
        throw ExchangeError.failed("read \(name)", code: errno)
      }
      data.append(contentsOf: chunk[0..<count])
    }
    guard data.count <= Self.sizeCap else { throw ExchangeError.untrusted("\(name) is too large") }
    return try JSONDecoder().decode(type, from: data)
  }

  /// A file that is not there is not an error.
  public func remove(_ name: String) throws {
    guard unlink(try file(name)) == 0 || errno == ENOENT else {
      throw ExchangeError.failed("remove \(name)", code: errno)
    }
  }

  /// Takes one waiting request for this process alone: the rename succeeds for one claimer only.
  public func claimRequest() throws -> (id: UUID, request: NotifierRequest)? {
    try check()
    for name in try names().sorted() where name.hasSuffix(Self.requestSuffix) {
      guard let id = UUID(uuidString: String(name.dropLast(Self.requestSuffix.count))) else {
        continue
      }
      let claimed = name + Self.claimedSuffix
      guard rename(try file(name), try file(claimed)) == 0 else {
        if errno == ENOENT { continue }
        throw ExchangeError.failed("claim \(name)", code: errno)
      }
      // Removed whether or not it can be read: a refused request is not tried again.
      do {
        let request = try read(NotifierRequest.self, from: claimed)
        try remove(claimed)
        return (id, request)
      } catch {
        try remove(claimed)
        throw error
      }
    }
    return nil
  }

  /// Removes requests, results and half-written files that nobody came for.
  public func sweep(now: Date) throws {
    try check()
    for name in try names() where Self.isPassing(name) {
      var info = stat()
      guard lstat(try file(name), &info) == 0 else { continue }
      let age = now.timeIntervalSince1970 - TimeInterval(info.st_mtimespec.tv_sec)
      if age > Self.sweepAge { try remove(name) }
    }
  }

  /// Whether `name` is one this exchange gives a file that only passes through the folder.
  private static func isPassing(_ name: String) -> Bool {
    func named(_ text: Substring) -> Bool { UUID(uuidString: String(text)) != nil }
    if name.hasPrefix("."), name.hasSuffix(stagedSuffix) {
      return named(name.dropFirst().dropLast(stagedSuffix.count))
    }
    return [requestSuffix, resultSuffix, requestSuffix + claimedSuffix].contains {
      name.hasSuffix($0) && named(name.dropLast($0.count))
    }
  }

  private func names() throws -> [String] {
    do { return try FileManager.default.contentsOfDirectory(atPath: path) } catch {
      throw ExchangeError.failed("list \(path): \(error)", code: 0)
    }
  }

  private func file(_ name: String) throws -> String {
    guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else {
      throw ExchangeError.untrusted("\(name) is not a file name")
    }
    return "\(path)/\(name)"
  }

  private var parent: String { (path as NSString).deletingLastPathComponent }

  private func check() throws {
    for folder in [parent, path] {
      var info = stat()
      guard lstat(folder, &info) == 0 else {
        throw ExchangeError.failed("look at \(folder)", code: errno)
      }
      guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(), info.st_mode & 0o077 == 0
      else { throw ExchangeError.untrusted("\(folder) is not a private folder of this user") }
    }
  }
}
