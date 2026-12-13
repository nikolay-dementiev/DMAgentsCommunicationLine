import AgentMailTestSupport
import Foundation
import Testing

/// A failure of the harness itself must be seen: a test that goes on after one can pass for the
/// wrong reason. The cases that end the process run in a child process of their own.
@Suite struct HarnessVisibilityTests {
  @Test func aProcessListThatFailsIsAnErrorNotAnEmptyList() async throws {
    let service = try await CommlineTestService.start()

    await #expect(throws: HarnessError.self, "no list is not the same as no waiter") {
      try await service.waitProcessCount(processList: "/usr/bin/false")
    }
  }

  @Test func aSweepThatCannotListItsFolderSaysSo() async {
    let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) {
      CommlineTestService.sweepStaleServices(in: "/nonexistent/sweep")
    }

    #expect(
      text(result).contains("cannot list /nonexistent/sweep"), "stderr was: \(text(result))")
  }

  @Test func aFolderThatCannotBeMadeEndsTheRunAndNamesIt() async {
    let result = await #expect(processExitsWith: .failure, observing: [\.standardErrorContent]) {
      _ = TemporaryFolder(under: "/dev/null")
    }

    #expect(text(result).contains("cannot create /dev/null/am-"), "stderr was: \(text(result))")
  }

  @Test func aFileThatCannotBeWrittenEndsTheRunAndNamesIt() async {
    let result = await #expect(processExitsWith: .failure, observing: [\.standardErrorContent]) {
      let folder = TemporaryFolder()
      folder.write("plain", "")
      folder.write("plain/below", "a file cannot hold another one")
    }
    defer { discard(folderNamedIn: text(result)) }

    #expect(text(result).contains("/plain/below"), "stderr was: \(text(result))")
  }

  @Test func aFileThatCannotBeReadIsNotTakenForAMissingOne() async {
    let result = await #expect(processExitsWith: .failure, observing: [\.standardErrorContent]) {
      let folder = TemporaryFolder()
      FileManager.default.createFile(atPath: folder.file("bytes"), contents: Data([0xFF, 0xFE, 0]))
      _ = folder.read("bytes")
    }
    defer { discard(folderNamedIn: text(result)) }

    #expect(text(result).contains("cannot read"), "stderr was: \(text(result))")
  }

  @Test func aMissingFileStillReadsAsNothing() {
    #expect(TemporaryFolder().read("never-written") == nil)
  }

  @Test func aFolderThatCannotBeRemovedIsReported() async {
    let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) {
      let folder = TemporaryFolder()
      folder.write("locked/file", "")
      _ = chmod(folder.file("locked"), 0o500)
    }
    defer { discard(folderNamedIn: text(result)) }

    #expect(text(result).contains("cannot remove /tmp/am-"), "stderr was: \(text(result))")
  }
}

private func text(_ result: ExitTest.Result?) -> String {
  String(decoding: result?.standardErrorContent ?? [], as: UTF8.self)
}

/// A child that ended, or could not clean up, leaves its folder; the message names it.
private func discard(folderNamedIn message: String) {
  guard let range = message.range(of: "/tmp/am-[0-9a-f]{8}", options: .regularExpression) else {
    return
  }
  let path = String(message[range])
  _ = chmod("\(path)/locked", 0o700)
  do {
    try FileManager.default.removeItem(atPath: path)
  } catch {
    Issue.record("cannot remove \(path) left by a child test: \(error)")
  }
}
