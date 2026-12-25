import CommunicationLineInstall
import CommunicationLineSetup
import CommunicationLineWire
import Darwin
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
        say: sayError, run: runTool),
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

/// The installed `mail-hook`, run on the terminal of the person. Its error output is passed on
/// without the notice of a first start: an agent that setup just made has no cursor yet.
public struct MailHook: HookRunner {
  public typealias Run = @Sendable (String, [String], Int32) throws -> Int32

  private let program: String
  private let say: @Sendable (Data) throws -> Void
  private let run: Run

  /// `run` gets the descriptor that takes the error output of the program.
  public init(
    program: String, say: @escaping @Sendable (Data) throws -> Void, run: @escaping Run
  ) {
    self.program = program
    self.say = say
    self.run = run
  }

  public func mailHook(_ arguments: [String]) throws -> Int32 {
    // A file, not a pipe: nothing reads while the program runs.
    var template = Array((NSTemporaryDirectory() + "commline-hook-XXXXXX").utf8CString)
    let descriptor = mkstemp(&template)
    guard descriptor >= 0 else {
      throw ApplyIncomplete(reason: "no file for the output of \(program): errno \(errno)")
    }
    let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    guard unlink(template) == 0 else {
      throw ApplyIncomplete(reason: "the file for the output of \(program) stays: errno \(errno)")
    }
    let outcome = Result { try run(program, arguments, descriptor) }
    try file.seek(toOffset: 0)
    try say(Self.withoutFirstStart(try file.readToEnd() ?? Data()))
    return try outcome.get()
  }

  private static func withoutFirstStart(_ output: Data) -> Data {
    let lines = String(decoding: output, as: UTF8.self)
      .split(separator: "\n", omittingEmptySubsequences: false)
    let kept = lines.filter {
      !($0.hasPrefix("mail-hook: cursor ")
        && $0.hasSuffix(" does not exist; every entry is shown"))
    }
    return Data(kept.joined(separator: "\n").utf8)
  }
}
