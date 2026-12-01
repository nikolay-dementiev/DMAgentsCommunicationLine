import CommunicationLineInstall
import Foundation
import Testing

/// The instruction file and the mail command file that `agent add` writes tell an agent what to
/// run. Every command they show is run here, in the order of the text, with the installed programs
/// of a temporary home.
struct AgentTextsEndToEndTests {
  @Test func test_everyCommandOfTheInstructionFile_runsAndDoesWhatItSays() throws {
    let desk = try AgentDesk()

    try desk.follow(
      desk.agent.instructionFile,
      promising: [.lists, .prints, .sends, .acknowledges, .wakes])
  }

  @Test func test_everyCommandOfTheMailCommandFile_runsAndDoesWhatItSays() throws {
    let desk = try AgentDesk()
    let file = try #require(desk.agent.commandFile, "the client has a mail command file")

    try desk.follow(file, promising: [.lists, .prints, .acknowledges, .wakes])
  }
}

/// What a command line of a text promises. It belongs to the place of the line in the text, not to
/// the command found there.
private enum Promise {
  case lists, prints, sends, acknowledges, wakes
}

/// One agent as `agent add` leaves it, and a second principal to exchange mail with.
private struct AgentDesk {
  /// The commands an agent's text may show. Nothing else is started, whatever a text says.
  private static let agentCommands: Set<String> = ["inbox", "read", "send", "acknowledge", "wait"]

  let world: InstalledWorld
  let agent: AgentSetupReport
  let peer: AgentSetupReport

  init() throws {
    world = try InstalledWorld()
    _ = try world.install()
    agent = try world.addAgent(family: "ops", name: "alice", client: .claudeCode)
    peer = try world.addAgent(family: "ops", name: "bob")
  }

  /// Runs every command in backticks that begins with the invocation of the agent. There must be
  /// one for each promise, and the program may be named nowhere else, so a line added to a text
  /// needs its promise here.
  func follow(_ file: String, promising promises: [Promise]) throws {
    let text = try String(contentsOfFile: file, encoding: .utf8)
    let invocation =
      "'\(world.layout.clientBinary.path)' --store '\(world.layout.storeFolder.path)' "
      + "--token-file '\(agent.tokenFile)' "
    let spans = text.split(separator: "`", omittingEmptySubsequences: false).enumerated()
      .filter { $0.offset % 2 == 1 }.map { String($0.element) }
    // A command written any other way, or in a fenced block, would not be run.
    let shown = spans.filter { $0.contains(HostLayout.clientName) }
    try #require(
      shown.allSatisfy { $0.hasPrefix(invocation) },
      "every command shown uses the invocation of the agent: \(shown)")
    let tails = shown.map { String($0.dropFirst(invocation.count)) }
    try #require(tails.count == promises.count, "one promise for each command: \(tails)")
    // A command on a line without backticks is not among the spans.
    let mentions = text.components(separatedBy: world.layout.clientBinary.path).count - 1
    try #require(mentions == tails.count, "the program is named only in those commands: \(text)")

    let message = try send(subject: "the first")
    // Every line is checked before the first one runs.
    let commands = try tails.map { try arguments(of: $0, message: message) }
    for (promise, command) in zip(promises, commands) {
      // The first message is acknowledged by now, and a waiter returns only for pending mail.
      if promise == .wakes, try inbox(of: agent).isEmpty { _ = try send(subject: "the second") }
      let output = try run(command)
      try check(promise, of: command, message: message, output: output)
    }
  }

  /// The arguments a line stands for once its placeholders are filled in. No shell reads the line.
  private func arguments(of tail: String, message: String) throws -> [String] {
    try #require(
      tail.allSatisfy { $0.isLetter || $0.isNumber || " -<>".contains($0) },
      "a line of plain words and placeholders: \(tail)")
    let filled = tail.replacingOccurrences(of: "<message-id>", with: message)
      .replacingOccurrences(of: "<principal-id>", with: peer.principalID)
      .replacingOccurrences(of: "--subject <text>", with: "--subject 'a reply'")
      .replacingOccurrences(of: "--body <text>", with: "--body 'the answer'")
    try #require(
      !filled.contains("<") && !filled.contains(">"), "every placeholder is known: \(tail)")
    // Single quotes keep a text with spaces in one word, as in the texts.
    let words = filled.split(separator: "'", omittingEmptySubsequences: false).enumerated()
      .flatMap { part in
        part.offset % 2 == 1
          ? [String(part.element)] : part.element.split(separator: " ").map(String.init)
      }
    try #require(
      words.first.map(Self.agentCommands.contains) == true, "a command of an agent: \(tail)")
    return words
  }

  /// Runs the command with the store and the token file of the agent, as the invocation names them.
  private func run(_ command: [String]) throws -> String {
    let child = try world.spawn(command, tokenFile: agent.tokenFile)
    guard let status = child.waitForExit(seconds: 10) else {
      child.terminate()
      throw ProcessError.didNotStart("commline \(command) did not finish in 10 s")
    }
    #expect(status == 0, "commline \(command) succeeds: \(child.standardError)")
    return child.standardOutput
  }

  private func check(_ promise: Promise, of command: [String], message: String, output: String)
    throws
  {
    switch promise {
    case .lists:
      #expect(output.hasPrefix(message + "\t"), "the list shows the message: \(output)")
    case .prints:
      #expect(output.contains("Subject: the first\n"), "the subject is printed: \(output)")
      #expect(output.contains("\nbody of the first"), "the body is printed: \(output)")
      #expect(try inbox(of: agent) == [message], "reading does not acknowledge")
    case .sends:
      let sent = output.trimmingCharacters(in: .newlines)
      #expect(try inbox(of: peer) == [sent], "the second principal has exactly that message")
      let received = try world.run(["read", sent], tokenFile: peer.tokenFile).out
      #expect(received.contains("Subject: a reply\n"), "with the subject given: \(received)")
      #expect(received.hasSuffix("\nthe answer"), "and the body given: \(received)")
    case .acknowledges:
      #expect(try inbox(of: agent).isEmpty, "the message has left the inbox")
    case .wakes:
      #expect(output == "mail\n", "the waiter says that mail is waiting: \(output)")
      // With mail pending, a wait that has a time limit prints the same.
      #expect(command.contains("--until-mail"), "the waiter has no time limit: \(command)")
    }
  }

  /// A message from the second principal to the agent; its id.
  private func send(subject: String) throws -> String {
    let result = try world.run(
      [
        "send", "--to", agent.principalID, "--subject", subject, "--body", "body of \(subject)",
      ], tokenFile: peer.tokenFile)
    try #require(result.status == 0, "send \(subject): \(result.err)")
    return result.out
  }

  private func inbox(of principal: AgentSetupReport) throws -> [String] {
    try world.inboxIDs(tokenFile: principal.tokenFile)
  }
}
