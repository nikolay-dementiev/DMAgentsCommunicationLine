import CommunicationLineApplication
import CommunicationLineDomain
import CommunicationLineStart
import CommunicationLineSystem
import Darwin
import Foundation
import Testing

/// The post against real sockets of this test. A client session is never involved.
///
/// Nothing here waits for a thread: the kernel takes a connection into the backlog, so the other
/// end is accepted after the post has returned.
final class SocketInboxPosterTests {
  private let folder: String
  private let path: String
  private let line = Data("line\n".utf8)
  private let inspector = SystemProcessInspector()
  private var listener: Int32 = -1

  init() throws {
    folder = "/tmp/clp-" + UUID().uuidString.prefix(8).lowercased()
    path = folder + "/inbox"
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)
  }

  deinit {
    if listener >= 0 { close(listener) }
    try? FileManager.default.removeItem(atPath: folder)
  }

  private func listen(mode: mode_t = 0o600) throws {
    listener = socket(AF_UNIX, SOCK_STREAM, 0)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let name = Array(path.utf8)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: name) }
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    try #require(bound == 0 && Darwin.listen(listener, 4) == 0, "listening")
    chmod(path, mode)
    _ = fcntl(listener, F_SETFL, O_NONBLOCK)
  }

  /// What arrived, nil when nobody connected.
  private func received() -> Data? {
    let connection = accept(listener, nil, nil)
    guard connection >= 0 else { return nil }
    defer { close(connection) }
    _ = fcntl(connection, F_SETFL, O_NONBLOCK)
    var buffer = [UInt8](repeating: 0, count: 4096)
    let count = read(connection, &buffer, buffer.count)
    return Data(buffer.prefix(max(count, 0)))
  }

  private func ownProcess(startedLater: Int64 = 0) throws -> ClientProcess {
    let running = try #require(try inspector.process(of: getpid()))
    return ClientProcess(id: getpid(), startMilliseconds: running.startMilliseconds + startedLater)
  }

  private var poster: SocketInboxPoster { SocketInboxPoster(processes: inspector) }

  @Test func test_theLine_reachesTheProcessThatListens() throws {
    try listen()

    let outcome = poster.post(line, to: path, expecting: try ownProcess())

    #expect(outcome == .posted, "posted")
    #expect(received() == line, "all of it, then the end")
  }

  @Test func test_anotherProcessThanTheExpectedOne_getsNothing() throws {
    try listen()
    let sleeper = Process()
    sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
    sleeper.arguments = ["30"]
    try sleeper.run()
    defer { sleeper.terminate() }
    let other = try #require(
      try inspector.process(of: sleeper.processIdentifier), "the other process runs")

    let outcome = poster.post(
      line, to: path,
      expecting: ClientProcess(
        id: sleeper.processIdentifier, startMilliseconds: other.startMilliseconds))

    #expect(outcome == .notPosted(reason: "other_process"), "refused")
    #expect(received() == Data(), "connected, not a byte sent")
  }

  @Test func test_theRightProcessIDWithAnotherStartTime_getsNothing() throws {
    try listen()

    let outcome = poster.post(line, to: path, expecting: try ownProcess(startedLater: 1))

    #expect(outcome == .notPosted(reason: "other_process"), "a later process of that id")
    #expect(received() == Data(), "not a byte sent")
  }

  @Test(arguments: [mode_t(0o660), 0o604, 0o620])
  func test_aSocketOthersMayUse_isNotUsed(_ mode: mode_t) throws {
    try listen(mode: mode)

    let outcome = poster.post(line, to: path, expecting: try ownProcess())

    #expect(outcome == .notPosted(reason: "unsafe_socket"), "refused")
    #expect(received() == nil, "not even connected")
  }

  @Test func test_aSocketOfAnotherUser_isNotUsed() throws {
    try listen()
    let poster = SocketInboxPoster(processes: inspector, userID: geteuid() + 1)

    let outcome = poster.post(line, to: path, expecting: try ownProcess())

    #expect(outcome == .notPosted(reason: "unsafe_socket"), "refused")
    #expect(received() == nil, "not even connected")
  }

  @Test func test_aLinkOrAFileAtTheAddress_isNotUsed() throws {
    try listen()
    let link = folder + "/link"
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: path)
    let file = folder + "/file"
    FileManager.default.createFile(atPath: file, contents: Data())
    chmod(file, 0o600)
    let own = try ownProcess()
    let long = folder + "/" + String(repeating: "x", count: 200)
    let unsafe = PostOutcome.notPosted(reason: "unsafe_socket")
    let none = PostOutcome.notPosted(reason: "no_socket")

    #expect(poster.post(line, to: link, expecting: own) == unsafe, "a link")
    #expect(poster.post(line, to: file, expecting: own) == unsafe, "a file")
    #expect(poster.post(line, to: folder + "/none", expecting: own) == none, "nothing there")
    #expect(poster.post(line, to: long, expecting: own) == none, "no socket has such a path")
    #expect(received() == nil, "nobody connected")
  }

  @Test func test_aListenerThatIsGone_getsNothing() throws {
    try listen()
    close(listener)
    listener = -1

    let outcome = poster.post(line, to: path, expecting: try ownProcess())

    #expect(outcome == .notPosted(reason: "no_connection"), "refused by the system")
  }

  /// Once one byte is out, the line may be in the session.
  @Test(arguments: [(0, PostOutcome.notPosted(reason: "write_failed")), (2, .notKnown)])
  func test_aFailedWrite_isNotPostedOnlyBeforeTheFirstByte(
    _ first: Int, _ expected: PostOutcome
  ) throws {
    try listen()
    let writes = Writes(first: first)
    let poster = SocketInboxPoster(processes: inspector, write: { _, _, _ in writes.next() })

    #expect(poster.post(line, to: path, expecting: try ownProcess()) == expected)
  }

  @Test func test_aSocketThatTakesNothingMore_isGivenUpInTime() throws {
    try listen()
    let poster = SocketInboxPoster(processes: inspector, patience: 0.2)
    let large = Data(repeating: 0x61, count: 8 << 20)

    let outcome = poster.post(large, to: path, expecting: try ownProcess())

    #expect(outcome == .notKnown, "part of it is out")
  }
}

/// A write that takes `first` bytes once and fails from then on.
private final class Writes: @unchecked Sendable {
  private var first: Int

  init(first: Int) { self.first = first }

  func next() -> Int {
    defer { first = 0 }
    if first > 0 { return first }
    errno = EPIPE
    return -1
  }
}
