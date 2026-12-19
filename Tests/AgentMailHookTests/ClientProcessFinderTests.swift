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

  private func found(_ path: String, _ client: ClientKind) -> Int32? {
    let table: [Int32: (parent: Int32, path: String)] = [
      50: (49, "/bin/sh"), 49: (1, path),
    ]
    return ClientProcessFinder.find(from: 50, client: client, ancestry: FakeTree(table: table))
  }

  @Test(arguments: [
    "/h/.local/share/claude/versions/2.1.352",
    "/o/lib/node_modules/@anthropic-ai/claude-code/bin/claude.exe",
    "/Apps/claude.app/Contents/MacOS/claude",
  ])
  func test_theInstallShapesOfClaudeCode_areRecognised(path: String) {
    #expect(found(path, .claudeCode) == 49, "\(path)")
  }

  @Test(arguments: [
    "/x/versions/2.1.0", "/h/claude/versions", "/h/claude/versions/2.1.0/helper",
    "/h/claude/versions/", "/h/claude/version/2.1.0", "/h/other/claude/versions",
    "/h/claude.exe/versions/1", "/h/xclaude/versions/2.1.0", "/h/claude/versions/a/b",
  ])
  func test_nearMissesOfTheVersionedShape_areRefused(path: String) {
    #expect(found(path, .claudeCode) == nil, "\(path)")
  }

  @Test(arguments: [
    "/o/lib/node_modules/@openai/codex/vendor/aarch64-apple-darwin/bin/codex",
    "/opt/homebrew/Caskroom/codex/0.179.0/bin/codex",
  ])
  func test_theInstallShapesOfCodex_areRecognised(path: String) {
    #expect(found(path, .codex) == 49, "\(path)")
  }

  @Test func test_theVersionedShapeOfOneClient_isNotTheShapeOfAnother() {
    #expect(found("/h/claude/versions/2.1.0", .codex) == nil, "claude's layout is not codex's")
    #expect(found("/h/codex/versions/2.1.0", .claudeCode) == nil, "codex's is not claude's")
  }
}
