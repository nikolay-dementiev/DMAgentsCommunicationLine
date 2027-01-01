import CommunicationLineCLI
import Foundation
import Testing

/// The command catalog is the one list of what `commline` accepts. These tests are generated from
/// that list, so a command or option added to it is covered without a new test.
struct CommandSpecTests {
  private static let specs = CommandSpecs.all
  private static let everyOption: [OptionSpec] =
    CommandSpecs.globalOptions + specs.flatMap(\.options)

  private func words(_ spec: CommandSpec) -> String { spec.words.joined(separator: " ") }

  @Test func test_theCatalog_listsFiftySixCommands_thirteenOfThemOnTheHost() {
    #expect(Self.specs.count == 56, "35 service commands and 21 that are not sent as a request")
    #expect(
      Self.specs.filter { $0.audience == .host }.map(words).sorted()
        == [
          "autostart state", "autostart stop", "install", "mail-wake disable", "mail-wake enable",
          "owner recover",
          "setup apply", "setup discover", "setup doctor", "setup link", "setup plan", "setup undo",
          "uninstall",
        ],
      "the host commands, which need no service")
    #expect(
      Self.specs.filter { !$0.takesGlobalOptions }.map(words).sorted()
        == [
          "agent add", "agent check", "autostart disable", "autostart enable", "autostart log",
          "autostart resume", "autostart state",
          "autostart status", "autostart stop", "family migrate", "install", "mail-wake disable",
          "mail-wake enable", "owner recover", "setup apply", "setup discover", "setup doctor",
          "setup link",
          "setup plan", "setup undo", "uninstall",
        ],
      "the twenty-one commands that declare their own options")
  }

  @Test func test_everyCommand_hasASummaryAndAnAudience_andNoTwoShareTheirWords() {
    for spec in Self.specs {
      #expect(
        !spec.summary.trimmingCharacters(in: .whitespaces).isEmpty,
        "\(words(spec)) has a summary")
      for option in spec.options {
        #expect(!option.summary.isEmpty, "--\(option.name) of \(words(spec)) has a summary")
      }
    }
    let names = Self.specs.map(words)
    #expect(Set(names).count == names.count, "no two commands have the same words: \(names)")
  }

  @Test func test_noOptionIsDeclaredWithTwoKinds() {
    var kinds: [String: Bool] = [:]
    for option in Self.everyOption {
      if let known = kinds[option.name] {
        #expect(known == option.takesValue, "--\(option.name) is declared as a flag and as a value")
      }
      kinds[option.name] = option.takesValue
    }
  }

  @Test func test_everyDeclaredValueOption_acceptsAValueInline_andAsTheNextArgument() {
    for spec in Self.specs {
      let positionals = spec.positionals.map { _ in "x" }
      for option in spec.options + CommandSpecs.globalOptions where option.takesValue {
        for form in [["--\(option.name)=v"], ["--\(option.name)", "v"]] {
          let harness = CLIHarness()
          _ = harness.run(spec.words + positionals + form)
          #expect(
            !harness.standardError.contains("unknown option")
              && !harness.standardError.contains("needs a value"),
            "\(words(spec)) \(form) is parsed as an option with a value: \(harness.standardError)")
        }
      }
    }
  }

  @Test func test_everyDeclaredFlag_refusesAnInlineValue() {
    for spec in Self.specs {
      let positionals = spec.positionals.map { _ in "x" }
      for option in spec.options + CommandSpecs.globalOptions where !option.takesValue {
        let harness = CLIHarness()
        let status = harness.run(spec.words + positionals + ["--\(option.name)=v"])
        #expect(
          status == CommandExitStatus.usage.rawValue,
          "\(words(spec)) --\(option.name)=v is a usage error")
        #expect(
          harness.standardError.contains("--\(option.name) takes no value"),
          "\(words(spec)) says that --\(option.name) takes no value: \(harness.standardError)")
      }
    }
  }

  @Test func test_anOptionNoCommandDeclares_isUnknown() {
    let harness = CLIHarness()
    let status = harness.run(["inbox", "--no-such-option"])
    #expect(status == CommandExitStatus.usage.rawValue, "an undeclared option is a usage error")
    #expect(
      harness.standardError.contains("unknown option --no-such-option"),
      "and it is named: \(harness.standardError)")
  }
}
