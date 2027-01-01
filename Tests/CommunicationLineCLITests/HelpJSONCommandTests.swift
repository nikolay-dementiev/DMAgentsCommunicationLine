import CommunicationLineCLI
import Foundation
import Testing

/// `help --json` prints the command catalog as one document and touches nothing, like the text help.
struct HelpJSONCommandTests {
  private let broken = ["--token-file", "/nonexistent/token"]

  private func run(_ arguments: [String]) -> (status: Int32, harness: CLIHarness) {
    let harness = CLIHarness()
    return (harness.run(arguments), harness)
  }

  private func document(_ arguments: [String]) throws -> [String: Any] {
    let outcome = run(arguments + broken)
    #expect(outcome.status == 0, "\(arguments) exits 0: \(outcome.harness.standardError)")
    #expect(outcome.harness.standardError.isEmpty, "\(arguments) writes nothing to stderr")
    #expect(outcome.harness.connectedSockets.isEmpty, "\(arguments) connects to nothing")
    #expect(outcome.harness.connection.requests.isEmpty, "\(arguments) sends nothing")
    #expect(
      outcome.harness.host.installs.isEmpty && outcome.harness.host.agents.isEmpty
        && outcome.harness.host.migrations.isEmpty && outcome.harness.host.recoveries.isEmpty,
      "\(arguments) makes no host call")
    #expect(
      outcome.harness.standardOutput.hasSuffix("}\n")
        && outcome.harness.standardOutput.split(separator: "\n").count == 1,
      "\(arguments) prints one line of JSON")
    return try #require(
      JSONSerialization.jsonObject(with: Data(outcome.harness.standardOutput.utf8))
        as? [String: Any], "\(arguments) prints an object: \(outcome.harness.standardOutput)")
  }

  private func commands(_ document: [String: Any]) throws -> [[String: Any]] {
    try #require(document["commands"] as? [[String: Any]], "the commands")
  }

  // MARK: - The whole catalog

  @Test func test_helpJSON_listsEveryCommandWithItsFacts() throws {
    let document = try document(["help", "--json"])
    let listed = try commands(document)

    #expect(document["version"] as? Int == 1, "the version")
    #expect(document["program"] as? String == "commline", "the program")
    #expect(
      listed.compactMap { $0["name"] as? String }
        == CommandSpecs.all.map { $0.words.joined(separator: " ") },
      "every command of the catalog, in its order")
    for (entry, spec) in zip(listed, CommandSpecs.all) {
      let name = spec.words.joined(separator: " ")
      #expect(entry["words"] as? [String] == spec.words, "\(name): words")
      #expect(entry["summary"] as? String == spec.summary, "\(name): summary")
      #expect(entry["audience"] as? String == spec.audience.rawValue, "\(name): audience")
      #expect(entry["takes_json"] as? Bool == spec.takesJSON, "\(name): takes_json")
      #expect(
        (entry["positionals"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
          == spec.positionals.map(\.name), "\(name): positionals")
      #expect(
        (entry["options"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
          == spec.options.map(\.name), "\(name): own options")
      #expect(
        entry["exactly_one_of"] as? [[String]] == spec.exactlyOneOf, "\(name): exactly one of")
      #expect(
        entry["at_most_one_of"] as? [[String]] == spec.atMostOneOf, "\(name): at most one of")
      #expect(entry["token"] is String, "\(name): the token it needs")
      #expect(entry.keys.contains("operation") && entry.keys.contains("document"), "\(name): keys")
    }
  }

  @Test func test_helpJSON_describesEveryOptionAndTheGlobalOptions() throws {
    let document = try document(["help", "--json"])

    let globals = try #require(document["global_options"] as? [[String: Any]], "global options")
    #expect(
      globals.compactMap { $0["name"] as? String } == CommandSpecs.globalOptions.map(\.name),
      "the global options of the catalog")
    let store = try #require(globals.first { $0["name"] as? String == "store" }, "--store")
    #expect(store["takes_value"] as? Bool == true, "takes a value")
    #expect(store["placeholder"] as? String == "folder", "its placeholder")
    #expect(store["required"] as? Bool == false, "not required")
    #expect(store["repeatable"] as? Bool == false, "not repeatable")
    let json = try #require(globals.first { $0["name"] as? String == "json" }, "--json")
    #expect(json["takes_value"] as? Bool == false, "a flag takes no value")
    #expect(json["placeholder"] is NSNull, "a flag has no placeholder")
    let send = try #require(try commands(document).first { $0["name"] as? String == "send" })
    let to = try #require(
      (send["options"] as? [[String: Any]])?.first { $0["name"] as? String == "to" }, "--to")
    #expect(to["repeatable"] as? Bool == true && to["required"] as? Bool == true, "to: flags")
  }

  @Test func test_helpJSON_theExitTableIsTheEnum() throws {
    let table = try #require(
      try document(["help", "--json"])["exit_statuses"] as? [[String: Any]], "exit statuses")

    #expect(
      table.compactMap { $0["code"] as? Int }
        == CommandExitStatus.allCases.map { Int($0.rawValue) }, "codes")
    #expect(
      table.compactMap { $0["name"] as? String } == CommandExitStatus.allCases.map(\.name), "names")
    #expect(
      table.compactMap { $0["meaning"] as? String } == CommandExitStatus.allCases.map(\.meaning),
      "meanings")
    #expect(table.first?["name"] as? String == "success", "the first is success")
  }

  @Test func test_helpJSON_tokenOperationAndDocument_ofSomeCommands() throws {
    let listed = try commands(document(["help", "--json"]))
    func entry(_ name: String) throws -> [String: Any] {
      try #require(listed.first { $0["name"] as? String == name }, Comment(rawValue: name))
    }

    #expect(try entry("whoami")["token"] as? String == "any", "whoami takes any token")
    #expect(try entry("whoami")["operation"] as? String == "whoami", "its operation")
    #expect(try entry("inbox")["token"] as? String == "own", "inbox takes the principal's own")
    #expect(try entry("activity")["token"] as? String == "owner", "activity takes the owner's")
    #expect(try entry("health")["token"] as? String == "owner_or_observer", "health")
    #expect(try entry("owner init")["token"] as? String == "none", "owner init takes none")
    #expect(try entry("install")["token"] as? String == "none", "a host command takes none")
    #expect(try entry("install")["operation"] is NSNull, "a host command has no operation")
    #expect(try entry("agent add")["operation"] is NSNull, "agent add is not one request")
    let whoami = try #require(try entry("whoami")["document"] as? [String: Any], "whoami document")
    #expect(whoami["name"] as? String == "whoami" && whoami["version"] as? Int == 1, "its name")
    #expect(try entry("acknowledge")["document"] is NSNull, "acknowledge prints no document")
  }

  @Test func test_everyCommandOfTheCatalog_namesItsDocument_orIsOnTheListOfThoseWithout() {
    let withoutDocument = [
      "acknowledge", "activity", "credential issue", "events", "grant add", "grant list",
      "grant revoke",
      "health cleanup", "mail-wake disable", "mail-wake enable", "observer issue",
      "observer revoke", "owner init", "owner rotate",
      "presence report", "principal create",
      "principal disable", "principal enable", "principal list", "rule add", "rule list",
      "rule remove", "setting get", "setting set", "starter issue", "starter revoke",
      "autostart allow", "autostart disallow", "autostart rights", "autostart stop",
      "autostart resume", "autostart enable", "autostart disable",
    ]

    let found = CommandSpecs.all.filter { $0.document == nil }.map {
      $0.words.joined(separator: " ")
    }

    #expect(
      found.sorted() == withoutDocument.sorted(),
      "a command that prints no versioned document is listed here on purpose; a new command names its document or is added with its reason"
    )
  }

  // MARK: - The forms

  @Test func test_oneCommand_throughEveryForm_isTheSameOneEntry() throws {
    for form in [
      ["whoami", "--help", "--json"], ["whoami", "-h", "--json"], ["help", "whoami", "--json"],
      ["--json", "help", "whoami"],
    ] {
      let document = try document(form)
      let listed = try commands(document)

      #expect(listed.count == 1, "\(form): one command")
      #expect(listed.first?["name"] as? String == "whoami", "\(form): whoami")
      #expect(document["global_options"] is [Any], "\(form): the global options are there too")
      #expect(document["exit_statuses"] is [Any], "\(form): and the exit table")
    }
  }

  @Test func test_aGroup_listsTheCommandsUnderIt() throws {
    let listed = try commands(document(["setting", "--help", "--json"]))

    #expect(
      listed.compactMap { $0["name"] as? String }
        == CommandSpecs.all.filter { $0.words.first == "setting" }.map {
          $0.words.joined(separator: " ")
        }, "the setting commands")
    #expect(listed.count >= 4, "get, list, audit and set")
  }

  @Test func test_dashDashHelpAlone_isTheWholeCatalog() throws {
    let listed = try commands(document(["--help", "--json"]))

    #expect(listed.count == CommandSpecs.all.count, "every command")
  }

  @Test func test_anUnknownName_isAUsageErrorDocument_andNothingOnStandardOutput() throws {
    let outcome = run(["help", "nosuch", "--json"])

    #expect(outcome.status == CommandExitStatus.usage.rawValue, "exit status 2")
    #expect(outcome.harness.standardOutput.isEmpty, "nothing on standard output")
    #expect(
      outcome.harness.standardError.hasPrefix("{\"error\":{\"code\":\"usage\""),
      "the error document: \(outcome.harness.standardError)")
  }

  @Test func test_withoutJSON_theHelpIsStillTheTextOfTheCatalog() {
    for form in [["--help"], ["help"], ["whoami", "--help"], ["help", "whoami"]] {
      let outcome = run(form)

      #expect(outcome.status == 0, "\(form): exit 0")
      #expect(!outcome.harness.standardOutput.hasPrefix("{"), "\(form): text, not a document")
      #expect(outcome.harness.standardOutput.contains("usage:"), "\(form): the usage text")
    }
  }
}
