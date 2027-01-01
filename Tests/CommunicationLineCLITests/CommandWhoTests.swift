import CommunicationLineCLI
import Testing

/// Who may run a command, and which options cannot be combined, as the catalog and the help say it.
struct CommandWhoTests {
  private func help(of words: [String]) -> String {
    let harness = CLIHarness()
    _ = harness.run(words + ["--help"])
    return harness.standardOutput
  }

  private func audience(of words: [String]) -> CommandAudience? {
    CommandSpecs.all.first { $0.words == words }?.audience
  }

  @Test func test_onlyTheHostCommands_runWithoutTheService() {
    #expect(
      CommandSpecs.all.filter { $0.audience == .host }.map { $0.words.joined(separator: " ") }
        .sorted() == [
          "autostart state", "autostart stop", "install", "mail-wake disable", "mail-wake enable",
          "owner recover",
          "setup apply",
          "setup discover", "setup doctor", "setup link", "setup plan", "setup undo", "uninstall",
        ],
      "the commands that need no service")
    #expect(audience(of: ["agent", "add"]) == .owner, "agent add asks the service as the owner")
    #expect(
      audience(of: ["family", "migrate"]) == .owner, "family migrate asks the service as the owner")
  }

  @Test func test_theTree_doesNotPromiseNoServiceToCommandsThatNeedIt() {
    let tree = help(of: [])
    let hostPart = tree.components(separatedBy: "Commands that run on this machine").last ?? ""
    let hostBlock = hostPart.components(separatedBy: "\n\n").first ?? ""

    #expect(!hostBlock.contains("agent add"), "agent add is not listed under the host commands")
    #expect(!hostBlock.contains("family migrate"), "nor family migrate")
    #expect(hostBlock.contains("commline install"), "install is")
  }

  @Test func test_settingGet_isForAnyPrincipal() {
    #expect(audience(of: ["setting", "get"]) == .agent, "an agent reads the setting that applies")
    #expect(
      help(of: ["setting", "get"]).contains("any principal"), "the help of setting get says so")
  }

  @Test func test_ownerInit_saysThatNoTokenIsNeeded() {
    let text = help(of: ["owner", "init"])

    #expect(text.contains("no token is needed"), "owner init creates the owner token: \(text)")
    #expect(!text.contains("with the owner token"), "and is not run with one")
  }

  @Test func test_healthAndPrincipalList_nameTheObserverToken() {
    for words in [["health"], ["principal", "list"]] {
      #expect(
        help(of: words).contains("observer token"), "\(words) accepts the observer token too")
    }
  }

  @Test func test_otherCommands_doNotClaimTheObserverToken() {
    for words in [["send"], ["principal", "create"], ["activity"]] {
      #expect(!help(of: words).contains("observer"), "\(words) does not accept the observer token")
    }
  }

  @Test func test_optionsThatCannotBeCombined_areShownAsSuch() {
    let migrate = help(of: ["family", "migrate"])
    let wait = help(of: ["wait"])

    #expect(
      migrate.contains("[--dry-run | --json]"), "the usage line of family migrate: \(migrate)")
    #expect(
      migrate.contains("Give at most one of --dry-run, --json."), "family migrate says it in words")
    #expect(
      wait.contains("[--timeout <seconds> | --until-mail]"), "the usage line of wait: \(wait)")
    #expect(
      wait.contains("Give at most one of --timeout, --until-mail."), "wait says it in words")
  }

  @Test func test_theGuards_stillRefuseTheCombinations() {
    let both = CLIHarness()
    let status = both.run([
      "family", "migrate", "--store", "/s", "--plan", "/p", "--dry-run", "--json",
    ])
    #expect(status == CommandExitStatus.usage.rawValue, "dry-run with json is refused")
    #expect(both.standardError.contains("takes no --json"), "with its own message")

    let wait = CLIHarness()
    let waitStatus = wait.run(["wait", "--store", "/s", "--timeout", "5", "--until-mail"])
    #expect(waitStatus == CommandExitStatus.usage.rawValue, "timeout with until-mail is refused")
    #expect(wait.standardError.contains("takes no --timeout"), "with its own message")
  }
}
