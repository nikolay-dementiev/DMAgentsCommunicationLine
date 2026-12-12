import AgentMailKit
import AgentMailTestSupport
import Foundation
import Testing

@Suite struct TerminalTests {
  private func pipeDescriptors() -> (read: Int32, write: Int32) {
    var fds: [Int32] = [0, 0]
    pipe(&fds)
    return (fds[0], fds[1])
  }

  @Test func aRealTerminalIsInteractiveAndReadsTheAnswer() throws {
    let pty = try PseudoTerminal()
    let terminal = PosixTerminal(
      input: pty.slave, output: pty.slave, controllingTerminal: pty.slavePath)
    #expect(terminal.isInteractive, "a pseudo-terminal on both ends is a terminal")
    pty.type("y\n")
    let answer = terminal.ask("Flip alice to dual? [y/N] ")
    #expect(answer == "y", "the typed line is returned without its newline")
    #expect(pty.printed().contains("Flip alice to dual?"), "the question is shown on the terminal")
  }

  @Test func pipesAreNotATerminal() {
    let input = pipeDescriptors()
    let output = pipeDescriptors()
    let terminal = PosixTerminal(
      input: input.read, output: output.write, controllingTerminal: "/dev/tty")
    #expect(!terminal.isInteractive, "pipes on both ends are not a terminal")
  }

  @Test func aTerminalOnlyOnStandardInputIsNotEnough() throws {
    let pty = try PseudoTerminal()
    let output = pipeDescriptors()
    let terminal = PosixTerminal(
      input: pty.slave, output: output.write, controllingTerminal: pty.slavePath)
    #expect(!terminal.isInteractive, "a terminal for stdin with stdout piped is refused")
  }

  @Test func aTerminalOnlyOnStandardOutputIsNotEnough() throws {
    let pty = try PseudoTerminal()
    let input = pipeDescriptors()
    let terminal = PosixTerminal(
      input: input.read, output: pty.slave, controllingTerminal: pty.slavePath)
    #expect(!terminal.isInteractive, "a terminal for stdout with stdin piped is refused")
  }

  @Test func withoutAControllingTerminalThereIsNoInteraction() throws {
    let pty = try PseudoTerminal()
    let terminal = PosixTerminal(
      input: pty.slave, output: pty.slave, controllingTerminal: "/nonexistent/tty")
    #expect(!terminal.isInteractive, "a terminal that cannot be opened as the controlling one")
  }

  @Test func endOfInputIsNoAnswer() throws {
    let pty = try PseudoTerminal()
    let terminal = PosixTerminal(
      input: pty.slave, output: pty.slave, controllingTerminal: pty.slavePath)
    pty.type("\u{04}")  // Ctrl-D at the start of a line
    #expect(terminal.ask("? ") == nil, "end of file is not a yes")
  }
}
