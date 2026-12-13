import CommunicationLineService
import Darwin
import Foundation
import Testing

/// Starts a child that sleeps and that only this file collects, so its end can be observed before
/// and after it is collected.
private func spawnSleeper() throws -> pid_t {
  var child: pid_t = 0
  let words = ["/bin/sleep", "60"]
  var arguments: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
  defer { arguments.forEach { free($0) } }
  let status = posix_spawn(&child, words[0], nil, nil, &arguments, environ)
  guard status == 0 else { throw SpawnFailed(status: status) }
  return child
}

private struct SpawnFailed: Error {
  let status: Int32
}

/// Ends the child and returns once it has exited, leaving it uncollected.
private func kill(leavingAZombie child: pid_t) -> Bool {
  var info = siginfo_t()
  return Darwin.kill(child, SIGKILL) == 0
    && waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT) == 0
}

private func collect(_ child: pid_t) -> Bool {
  var status: Int32 = 0
  return waitpid(child, &status, 0) == child
}

struct SystemProcessInspectorTests {
  private let inspector = SystemProcessInspector()

  @Test func test_aRunningChild_hasItsStartTimeAndOurUser() async throws {
    let before = Int64(Date().timeIntervalSince1970 * 1000)
    let child = try spawnSleeper()
    let after = Int64(Date().timeIntervalSince1970 * 1000)

    let first = try inspector.process(of: child)
    let second = try inspector.process(of: child)

    let seen = try #require(first)
    #expect(seen.userID == getuid(), "our own user")
    // The system stamps the start with its own clock reading, so allow a little around ours.
    #expect((before - 1000...after + 1000).contains(seen.startMilliseconds), "started just now")
    #expect(second == seen, "the start time does not change")
    #expect(await offPool { kill(leavingAZombie: child) }, "ended")
    #expect(await offPool { collect(child) }, "collected")
  }

  @Test func test_anExitedChild_doesNotRun_collectedOrNot() async throws {
    let child = try spawnSleeper()
    #expect(await offPool { kill(leavingAZombie: child) }, "ended")

    #expect(try inspector.process(of: child) == nil, "a zombie does not run")

    #expect(await offPool { collect(child) }, "collected")
    #expect(try inspector.process(of: child) == nil, "nor does a process that is gone")
  }

  @Test func test_theFirstProcess_isSeenAndBelongsToRoot() throws {
    #expect(try inspector.process(of: 1)?.userID == 0)
  }

  @Test(arguments: [Int32(0), -1, 99_999_999])
  func test_noProcessHasThatID(_ id: Int32) throws {
    #expect(try inspector.process(of: id) == nil, "\(id)")
  }
}
