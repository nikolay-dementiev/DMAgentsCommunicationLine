/// The release the mail programs belong to. The mail targets may not depend on the commline ones,
/// so this is a second copy of `ProductVersion`; a test fails when the two differ.
public enum AgentMailVersion {
  public static let current = "0.4.0"
}
