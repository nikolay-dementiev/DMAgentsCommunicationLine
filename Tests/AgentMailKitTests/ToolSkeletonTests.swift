import AgentMailKit
import Testing

@Suite struct ToolSkeletonTests {
  @Test(arguments: KitTool.allCases)
  func everyToolPrintsItsUsageForHelp(tool: KitTool) async {
    let result = await KitMain.execute(tool: tool, arguments: ["--help"], environment: [:])
    #expect(result.status == 0, "--help exits 0")
    #expect(result.stdout.contains(tool.rawValue), "the usage names the tool")
  }

  @Test func anUnknownOptionIsAUsageError() async {
    let result = await KitMain.execute(tool: .flip, arguments: ["--bogus"], environment: [:])
    #expect(result.status == 2, "usage errors exit 2")
    #expect(result.stdout.isEmpty, "a usage error prints nothing on stdout")
    #expect(result.stderr.contains("--bogus"), "the message names the option")
  }
}
