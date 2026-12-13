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
    await service.stop()
  }

  /// A pid file that cannot be understood must not read as "no service", or the folder of a
  /// service that still runs would be removed.
  @Test func aPidFileThatCannotBeReadLeavesItsFolderAloneAndSaysSo() async {
    let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) {
      let parent = TemporaryFolder()
      parent.write("am-owner/owner.pid", "not a number")
      parent.write("am-service/owner.pid", "999999")
      parent.write("am-service/service.pid", "not a number")

      CommlineTestService.sweepStaleServices(in: parent.path)

      let kept = ["am-owner", "am-service"].filter { parent.exists($0) }
      FileHandle.standardError.write(Data("kept \(kept)\n".utf8))
    }

    #expect(
      text(result).contains(#"kept ["am-owner", "am-service"]"#), "stderr was: \(text(result))")
    #expect(text(result).contains("am-owner is left alone"), "stderr was: \(text(result))")
    #expect(text(result).contains("am-service is left alone"), "stderr was: \(text(result))")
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

  @Test func aFileThatCannotReplaceAFolderEndsTheRunAndNamesIt() async {
    let result = await #expect(processExitsWith: .failure, observing: [\.standardErrorContent]) {
      let folder = TemporaryFolder()
      folder.write("taken/below", "")
      folder.write("taken", "a folder already has this name")
    }
    defer { discard(folderNamedIn: text(result)) }

    #expect(text(result).contains("cannot write /tmp/am-"), "stderr was: \(text(result))")
  }

  @Test func aFolderTheTestRemovedItselfIsNotReported() async {
    let result = await #expect(processExitsWith: .success, observing: [\.standardErrorContent]) {
      let folder = TemporaryFolder()
      do {
        try FileManager.default.removeItem(atPath: folder.path)
      } catch {
        fatalError("\(error)")
      }
    }

    #expect(!text(result).contains("cannot remove"), "stderr was: \(text(result))")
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
