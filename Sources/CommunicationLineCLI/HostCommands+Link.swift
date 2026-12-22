import CommunicationLineInstall
import CommunicationLineSetup
import CommunicationLineWire
import Foundation

extension SystemHostCommands {
  public func link(
    home: String?, planFile: String, printOnly: Bool, asJSON: Bool
  ) throws -> [String] {
    let data: Data
    do {
      data = try DiskFileProbe().contents(of: planFile, limit: Self.planLimit)
    } catch {
      throw PlanInvalid(reason: "cannot be read: \(error)")
    }
    let layout = layout(for: home)
    let outcome = try SetupLink(
      home: layout.home,
      otherHome: layout.home.standardizedFileURL.path
        != self.layout(for: nil).home.standardizedFileURL.path,
      prompt: Person(isInteractive: interactive, answer: askPerson),
      target: LinkTarget(home: layout.home),
      hooks: MailHook(
        program: MailLayout(home: layout.home).binFolder.appendingPathComponent("mail-hook").path,
        run: runTool),
      moved: moved(home), clean: { Renderer.escaped($0) }
    ).run(data, path: planFile, print: printOnly)
    switch outcome {
    case .linked(let files):
      if asJSON {
        return [try Self.line(Self.document("linked", files: files))]
      }
      return ["linked: the mail section is in \(files.count) file(s)"]
        + files.map { Renderer.escaped("  " + $0) }
    case .alreadyLinked:
      if asJSON { return [try Self.line(Self.document("already_linked", files: []))] }
      return ["already linked: nothing was written"]
    case .printed(let lines):
      if asJSON {
        return [
          try Self.line(
            .object([
              "version": .integer(1), "result": .string("printed"),
              "lines": .array(lines.map { .string($0) }),
            ]))
        ]
      }
      return lines
    }
  }

  private static func document(_ result: String, files: [String]) -> WireValue {
    .object([
      "version": .integer(1), "result": .string(result),
      "written": .array(files.map { .string($0) }),
    ])
  }
}

/// The installed `mail-hook`, run on the terminal of the person.
struct MailHook: HookRunner {
  let program: String
  let run: @Sendable (String, [String]) throws -> Int32

  func mailHook(_ arguments: [String]) throws -> Int32 { try run(program, arguments) }
}
