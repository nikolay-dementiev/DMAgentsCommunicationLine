/// The clients setup knows. A client that is not here is never named.
public enum ClientID: String, CaseIterable, Sendable {
  case claudeCode = "claude-code"
  case codex
  case geminiCli = "gemini-cli"
  case qwenCode = "qwen-code"
  case copilotCli = "copilot-cli"
}

/// Where a client keeps what it reads for every project. Each path was read on the vendor's own
/// page.
struct ClientPaths {
  let id: ClientID
  let folder: String
  /// The environment variable that moves the folder somewhere else.
  let mover: String
  let userFiles: [String]
  /// The settings file that can give the instruction file another name.
  let renamingSettings: String?

  static let all: [ClientPaths] = [
    ClientPaths(
      id: .claudeCode, folder: ".claude", mover: "CLAUDE_CONFIG_DIR",
      userFiles: [".claude/CLAUDE.md"], renamingSettings: nil),
    ClientPaths(
      id: .codex, folder: ".codex", mover: "CODEX_HOME",
      userFiles: [".codex/AGENTS.override.md", ".codex/AGENTS.md"], renamingSettings: nil),
    ClientPaths(
      id: .geminiCli, folder: ".gemini", mover: "GEMINI_CLI_HOME",
      userFiles: [".gemini/GEMINI.md"], renamingSettings: ".gemini/settings.json"),
    ClientPaths(
      id: .qwenCode, folder: ".qwen", mover: "QWEN_HOME",
      userFiles: [".qwen/QWEN.md"], renamingSettings: ".qwen/settings.json"),
    ClientPaths(
      id: .copilotCli, folder: ".copilot", mover: "COPILOT_HOME",
      userFiles: [".copilot/copilot-instructions.md"], renamingSettings: nil),
  ]
}
