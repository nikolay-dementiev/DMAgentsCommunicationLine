import CommunicationLineCLI
import Foundation
import Testing

/// The checks that come from the declarations: a required option, a group of which exactly one is
/// needed, and the summaries that help prints. Generated from the catalog.
struct CommandCheckTests {
  /// A command line for `spec` that gives every required option and one member of every
  /// exactly-one group, except what `leaving` names.
  private func line(for spec: CommandSpec, leaving: Set<String> = []) -> [String] {
    var arguments = spec.words + spec.positionals.map { _ in "x" }
    for option in spec.options where option.required && !leaving.contains(option.name) {
      // The files of `setup plan` have to be absolute paths.
      let value = ["answers", "out"].contains(option.name) ? "/agent" : "agent"
      arguments += option.takesValue ? ["--\(option.name)", value] : ["--\(option.name)"]
    }
    for group in spec.exactlyOneOf where leaving.isDisjoint(with: group) {
      if let member = spec.options.first(where: { $0.name == group[0] }) {
        arguments += member.takesValue ? ["--\(member.name)", "v"] : ["--\(member.name)"]
      }
    }
    return arguments
  }

  /// The global options a service command takes; a host command declares its own.
  private func globals(of spec: CommandSpec) -> [String] {
    spec.takesGlobalOptions ? ["--store", "/s", "--token-file", "/nonexistent"] : []
  }

  private func untouched(_ harness: CLIHarness) -> Bool {
    harness.connection.requests.isEmpty && harness.host.installs.isEmpty
      && harness.host.uninstalls.isEmpty && harness.host.agents.isEmpty
      && harness.host.migrations.isEmpty && harness.host.recoveries.isEmpty
  }

  @Test func test_aRequiredOption_leftOut_isAUsageError_thatNamesIt_andSendsNothing() {
    for spec in CommandSpecs.all {
      for option in spec.options where option.required {
        let harness = CLIHarness()
        let status = harness.run(
          line(for: spec, leaving: [option.name]) + globals(of: spec))

        #expect(
          status == CommandExitStatus.usage.rawValue,
          "\(spec.words) without --\(option.name) is a usage error")
        #expect(
          harness.standardError.contains("--\(option.name)"),
          "\(spec.words) names --\(option.name): \(harness.standardError)")
        #expect(untouched(harness), "\(spec.words) without --\(option.name) does nothing")
      }
    }
  }

  @Test func test_aGroupOfWhichExactlyOneIsNeeded_refusesNoneAndSeveral() {
    for spec in CommandSpecs.all {
      for group in spec.exactlyOneOf {
        let none = CLIHarness()
        let noneStatus = none.run(
          line(for: spec, leaving: Set(group)) + globals(of: spec))
        #expect(
          noneStatus == CommandExitStatus.usage.rawValue, "\(spec.words) with none of \(group)")
        #expect(
          none.standardError.contains("give exactly one of"),
          "\(spec.words) says exactly one of \(group): \(none.standardError)")
        #expect(untouched(none), "\(spec.words) with none of \(group) does nothing")

        let two = CLIHarness()
        var arguments = line(for: spec, leaving: Set(group))
        for name in group.prefix(2) {
          let option = spec.options.first { $0.name == name }
          arguments += option?.takesValue == true ? ["--\(name)", "v"] : ["--\(name)"]
        }
        let twoStatus = two.run(arguments + globals(of: spec))
        #expect(twoStatus == CommandExitStatus.usage.rawValue, "\(spec.words) with two of \(group)")
        #expect(
          two.standardError.contains("give exactly one of"),
          "\(spec.words) refuses two of \(group): \(two.standardError)")
        #expect(untouched(two), "\(spec.words) with two of \(group) does nothing")
      }
    }
  }

  @Test func test_theHelpOfEveryCommand_showsTheSummaryOfEachOptionAndPositional() {
    for spec in CommandSpecs.all {
      let harness = CLIHarness()
      _ = harness.run(spec.words + ["--help"])

      for positional in spec.positionals {
        #expect(
          harness.standardOutput.contains(positional.summary),
          "\(spec.words) --help explains <\(positional.name)>")
      }
      for option in spec.acceptedOptions {
        #expect(
          harness.standardOutput.contains(option.summary),
          "\(spec.words) --help explains --\(option.name)")
      }
    }
  }

  @Test func test_theHelpOfACommand_hasItsArgumentsAndOptionsSections() {
    for spec in CommandSpecs.all {
      let harness = CLIHarness()
      _ = harness.run(spec.words + ["--help"])

      #expect(
        harness.standardOutput.contains("Arguments:") == !spec.positionals.isEmpty,
        "\(spec.words) --help has an Arguments section exactly when it takes positionals")
      #expect(
        harness.standardOutput.contains("\nOptions:") == !spec.options.isEmpty,
        "\(spec.words) --help has an Options section exactly when it has options")
    }
  }
}
