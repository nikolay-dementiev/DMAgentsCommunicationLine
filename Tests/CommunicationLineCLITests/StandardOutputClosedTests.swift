import CommunicationLineCLI
import Darwin
import Foundation
import Testing

struct StandardOutputClosedTests {
  /// The real check watches standard output, so the test points it at a pipe of its own for a
  /// moment and puts the original back.
  private func withStandardOutput(
    pipedTo descriptors: [Int32], _ body: () -> Void
  ) {
    let saved = dup(STDOUT_FILENO)
    dup2(descriptors[1], STDOUT_FILENO)
    body()
    dup2(saved, STDOUT_FILENO)
    close(saved)
  }

  @Test func test_aPipeWithAReader_isNotClosed_andOneWithoutIsClosed() {
    var descriptors: [Int32] = [0, 0]
    #expect(pipe(&descriptors) == 0, "the pipe was made")
    var whileRead = true
    var afterwards = false
    withStandardOutput(pipedTo: descriptors) {
      whileRead = RunnerEnvironment.standardOutputClosed()
      close(descriptors[0])
      afterwards = RunnerEnvironment.standardOutputClosed()
    }
    close(descriptors[1])

    #expect(whileRead == false, "a reader is there, so the output is open")
    #expect(afterwards == true, "the reader went away, so the output is closed")
  }
}
