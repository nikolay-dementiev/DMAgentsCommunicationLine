import AgentMailShared
import Foundation

/// `mail-settings`: generates the view scripts from the master file.
enum SettingsTool {
  static func run(
    _ arguments: [String], environment: [String: String], dependencies: KitDependencies
  ) async throws -> KitResult {
    // Options that take a value are skipped with their value to find the subcommand.
    let valued = AddAgentTool.valued.union(ApplyTool.valued)
      .union(["--settings-dir", "--channel-timeout"])
    var index = 0
    var subcommandIndex: Int?
    while index < arguments.count {
      if valued.contains(arguments[index]) {
        index += 2
        continue
      }
      if !arguments[index].hasPrefix("--") {
        subcommandIndex = index
        break
      }
      index += 1
    }
    guard let subcommandIndex else {
      throw KitUsage(
        "a subcommand is needed: init, generate, mark-facade, contact, add-agent, remove-agent "
          + "or apply")
    }
    let subcommand = arguments[subcommandIndex]
    var rest = arguments
    rest.remove(at: subcommandIndex)
    switch subcommand {
    case "init":
      let options = try KitArguments.parse(rest, environment: environment)
      guard options.positional.isEmpty else { throw KitUsage("init takes no arguments") }
      return try InitTool.run(options, dependencies: dependencies)
    case "add-agent":
      let options = try KitArguments.parse(
        rest, environment: environment, valued: AddAgentTool.valued,
        boolean: AddAgentTool.boolean)
      return try await AddAgentTool.run(options, dependencies: dependencies)
    case "apply":
      let options = try KitArguments.parse(
        rest, environment: environment, valued: ApplyTool.valued, repeatable: ["--bind"])
      return try await ApplyTool.run(options, dependencies: dependencies)
    case "remove-agent":
      let options = try KitArguments.parse(
        rest, environment: environment, boolean: RemoveAgentTool.boolean)
      return try await RemoveAgentTool.run(options, dependencies: dependencies)
    case "generate":
      let options = try KitArguments.parse(rest, environment: environment)
      guard options.positional.isEmpty else { throw KitUsage("generate takes no arguments") }
      return try generate(options, dependencies: dependencies)
    case "mark-facade":
      let options = try KitArguments.parse(rest, environment: environment, boolean: ["--begin"])
      guard options.positional.count == 1 else { throw KitUsage("mark-facade needs one agent") }
      return try await MarkFacade.run(options, dependencies: dependencies)
    case "contact":
      let options = try KitArguments.parse(rest, environment: environment)
      guard options.positional.count == 3, ["add", "remove"].contains(options.positional[0]) else {
        throw KitUsage("contact needs add or remove, an agent and a target")
      }
      return try await ContactTool.run(options, dependencies: dependencies)
    default:
      throw KitUsage("unknown subcommand \(subcommand)")
    }
  }

  private static func generate(
    _ options: KitArguments, dependencies: KitDependencies
  ) throws -> KitResult {
    let store = MasterStore(
      directory: options.settingsDir, writer: dependencies.writer, clock: dependencies.clock)
    let master = try store.load().file
    let names = master.agents.keys.sorted()
    // Every name is checked before any file is written: one unsafe name stops the whole run.
    let scripts = try names.map { ($0, try ViewScript.text(agent: $0)) }
    for (name, text) in scripts {
      do {
        try AtomicFile.replace(
          path: "\(options.settingsDir)/agents_settings_\(name).sh", with: Data(text.utf8),
          mode: 0o700)
      } catch {
        throw KitFailure(code: "write_failed", message: "\(error)")
      }
    }
    if options.json { return KitRender.document(["written": names]) }
    return KitRender.done(names.map { "wrote agents_settings_\($0).sh\n" }.joined())
  }
}
