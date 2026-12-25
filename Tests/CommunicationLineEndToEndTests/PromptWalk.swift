import AgentMailKit
import CommunicationLineCLI
import CommunicationLineWire
import Foundation
import Testing

/// Says yes to every question, as the person at the terminal does.
private struct Yes: Terminal {
  var isInteractive: Bool { true }
  func ask(_ question: String) -> String? { "y" }
}

private final class Screen: @unchecked Sendable {
  var text = ""
}

/// A stranger's machine: a fixture home with nothing installed, a repository folder for `work/`,
/// and the commands of `PROMPT.md` run as they are written.
struct PromptWalk: @unchecked Sendable {
  let installed: InstalledWorld
  let repository: ShortFolder
  var home: URL { installed.layout.home }

  init() throws {
    installed = try InstalledWorld(subfolder: "fixture-home")
    repository = ShortFolder()
    try FileManager.default.createDirectory(
      at: repository.url.appendingPathComponent("work"), withIntermediateDirectories: true)
  }

  /// The command lines of `PROMPT.md`, in its order, by section.
  static func commands() throws -> [(section: String, words: [String])] {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("PROMPT.md")
    var section = ""
    var inside = false
    var found: [(String, [String])] = []
    for line in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n") {
      if line.hasPrefix("## ") {
        section = String(line.dropFirst(3))
      } else if line.hasPrefix("```") {
        inside.toggle()
      } else if inside, !line.isEmpty {
        found.append((section, line.split(separator: " ").map(String.init)))
      }
    }
    return found
  }

  /// The `commline` lines of the given sections, with the placeholders filled and nothing else
  /// changed.
  func lines(_ sections: [String], projects: [String] = []) throws -> [[String]] {
    let project = "'<project folder>'"
    return try Self.commands().filter {
      sections.contains($0.section) && $0.words.first == ".build/release/commline"
    }.map { command in
      let filled = command.words.dropFirst().joined(separator: " ")
        .replacingOccurrences(
          of: "--projects \(project)",
          with: projects.map { "--projects \($0)" }.joined(separator: " ")
        )
        .replacingOccurrences(of: "<repository>", with: repository.url.path)
      // The fixture paths hold no space, so the quotes of the prompt can go.
      return filled.replacingOccurrences(of: "'", with: "").split(separator: " ").map(String.init)
    }
  }

  /// Runs one line the way the built `commline` would, with the person answering yes.
  func run(_ arguments: [String]) throws -> (status: Int32, output: String, errors: String) {
    let screen = Screen()
    let errors = Screen()
    let output = Screen()
    let connect: @Sendable (String) -> any ServiceConnection = {
      SocketServiceConnection(socketPath: $0)
    }
    let home = home
    let host = SystemHostCommands(
      executableFolder: try builtExecutable("commline").deletingLastPathComponent(), userID: 501,
      defaultHome: home, launchd: installed.launchd, connect: connect, hasTerminal: { true },
      askPerson: {
        screen.text += $0
        return "y"
      },
      runTool: { program, words, descriptor in
        guard program.hasSuffix("/mail-settings") else {
          let child = try Child(
            URL(fileURLWithPath: program), words, environment: ["HOME": home.path])
          let status = child.waitForExit() ?? -1
          // Its error output goes to the terminal of the person, as a shell would show it.
          try FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
            .write(contentsOf: Data(child.standardError.utf8))
          return status
        }
        // The one program that asks on a terminal, answered here with the built code.
        let result = awaited {
          var dependencies = KitDependencies.live
          dependencies.terminal = Yes()
          return await KitMain.execute(
            tool: .settings, arguments: words, environment: ["HOME": home.path],
            dependencies: dependencies)
        }
        screen.text += result.stdout + result.stderr
        return result.status
      },
      sayError: { screen.text += String(decoding: $0, as: UTF8.self) })
    let status = CommandRunner(
      connect: connect, tokenReader: TokenReader(standardInput: { nil }),
      standardOutput: { output.text += $0 + "\n" },
      standardError: { errors.text += $0 + "\n" }, host: host
    ).run(arguments)
    return (status, output.text, errors.text + screen.text)
  }

  /// Every file under the home with its bytes.
  func files() throws -> [String: Data] {
    var found: [String: Data] = [:]
    let walker = FileManager.default.enumerator(atPath: home.path)
    while let name = walker?.nextObject() as? String {
      let url = home.appendingPathComponent(name)
      guard walker?.fileAttributes?[.type] as? FileAttributeType == .typeRegular else { continue }
      found[name] = try Data(contentsOf: url)
    }
    return found
  }
}
