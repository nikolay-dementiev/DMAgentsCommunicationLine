import CommunicationLineCLI
import Darwin
import Testing

struct StandardOutputClosedTests {
  /// The pipe is the test's own: replacing standard output of the test process would lose the
  /// output of the tests that run beside this one.
  @Test func test_aPipeWithAReader_isNotClosed_andOneWithoutIsClosed() async {
    var descriptors: [Int32] = [0, 0]
    #expect(pipe(&descriptors) == 0, "the pipe was made")
    let writeEnd = descriptors[1]
    defer { close(writeEnd) }

    let whileRead = RunnerEnvironment.standardOutputClosed(writeEnd)
    close(descriptors[0])
    // A child that another test is starting holds a copy of the read end for a moment, so the
    // hang-up is waited for before the check is asked.
    let hungUp = await offPool {
      var watched = pollfd(fd: writeEnd, events: Int16(POLLHUP), revents: 0)
      return poll(&watched, 1, Int32(hangGuard * 1000))
    }
    let afterwards = RunnerEnvironment.standardOutputClosed(writeEnd)

    #expect(whileRead == false, "a reader is there, so the output is open")
    #expect(hungUp == 1, "the last reader went away")
    #expect(afterwards == true, "without a reader the output is closed")
  }
}
