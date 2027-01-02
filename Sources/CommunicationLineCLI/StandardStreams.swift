import Darwin

/// The standard streams of the programs.
public enum StandardStreams {
  /// A write that fails must not end the process: after a closed terminal, or once the reader of a
  /// pipe is gone, the exit status is all that is left to carry the failure. So not `FileHandle`,
  /// which ends the process on a failed write, and no SIGPIPE while writing.
  public static func writeError(_ line: String) {
    let previous = signal(SIGPIPE, SIG_IGN)
    fputs(line + "\n", stderr)
    _ = signal(SIGPIPE, previous)
  }
}
