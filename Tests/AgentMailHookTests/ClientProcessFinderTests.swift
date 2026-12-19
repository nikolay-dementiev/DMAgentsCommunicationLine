import Darwin
import AgentMailHook
import Testing

private struct FakeTree: ProcessAncestry {
  /// pid -> (parent, executable path)
  let table: [Int32: (parent: Int32, path: String)]
  func parent(of pid: Int32) -> Int32? { table[pid]?.parent }
  func executablePath(of pid: Int32) -> String? { table[pid]?.path }
}

struct ClientProcessFinderTests {
  private let tree = FakeTree(table: [
    10: (9, "/bin/sh"),
    9: (8, "/Apps/claude.app/Contents/MacOS/claude"),
    8: (7, "/Apps/Claude.app/Contents/MacOS/Claude"),
    7: (1, "/sbin/launchd"),
  ])

  @Test func test_theClientAboveTheShell_isFoundByItsExecutableName() {
    #expect(
      ClientProcessFinder.find(from: 10, client: .claudeCode, ancestry: tree) == 9,
      "the process named claude")
  }

  @Test func test_theHooksDirectParent_isNotTakenWithoutBeingIdentified() {
    #expect(
      ClientProcessFinder.find(from: 10, client: .codex, ancestry: tree) == nil,
      "the shell above is not a Codex process, and no other is found")
  }

  @Test func test_aPlainNodeProcess_isNeverAccepted() {
    let node = FakeTree(table: [5: (4, "/usr/local/bin/node"), 4: (1, "/sbin/launchd")])
    #expect(
      ClientProcessFinder.find(from: 5, client: .claudeCode, ancestry: node) == nil,
      "node cannot be told from another node by its path")
  }

  @Test func test_aNameThatOnlyContainsTheClientName_isNotAccepted() {
    let other = FakeTree(table: [5: (4, "/x/claude-helper"), 4: (1, "/sbin/launchd")])
    #expect(
      ClientProcessFinder.find(from: 5, client: .claudeCode, ancestry: other) == nil,
      "the whole name has to match")
  }

  @Test func test_theWalk_stopsAtItsDepthLimit() {
    var table: [Int32: (parent: Int32, path: String)] = [:]
    for pid: Int32 in 100..<130 { table[pid] = (pid + 1, "/bin/sh") }
    table[130] = (1, "/Apps/codex")
    #expect(
      ClientProcessFinder.find(from: 100, client: .codex, ancestry: FakeTree(table: table)) == nil,
      "a client further up than the limit is not looked for")
  }

  @Test func test_aLoopInTheTree_endsTheWalk() {
    let loop = FakeTree(table: [5: (6, "/bin/sh"), 6: (5, "/bin/sh")])
    #expect(
      ClientProcessFinder.find(from: 5, client: .codex, ancestry: loop) == nil, "no endless walk")
  }

  @Test func test_theSystemTree_knowsTheParentAndThePathOfThisProcess() {
    let system = SystemProcessAncestry()
    let me = getpid()

    #expect(system.parent(of: me) == getppid(), "the parent comes from the kernel")
    let path = system.executablePath(of: me) ?? ""
    #expect(path.hasPrefix("/"), "an absolute path: \(path)")
    #expect(system.parent(of: 2_000_000_000) == nil, "a pid nobody has")
    #expect(system.executablePath(of: 2_000_000_000) == nil, "a pid nobody has")
  }
}
