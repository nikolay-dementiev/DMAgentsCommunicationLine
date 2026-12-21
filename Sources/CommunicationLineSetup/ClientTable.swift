/// The clients setup knows. A client that is not here is never named.
public enum ClientID: String, CaseIterable, Sendable {
  case claudeCode = "claude-code"
  case codex
  case geminiCli = "gemini-cli"
  case qwenCode = "qwen-code"
  case copilotCli = "copilot-cli"
}
