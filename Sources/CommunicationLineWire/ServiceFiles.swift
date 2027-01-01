/// The names of the files the service keeps inside the store folder, shared by the service and its
/// clients.
public enum ServiceFiles {
  /// The database of a store. A folder without it is no store.
  public static let databaseName = "commline.sqlite"
  public static let socketName = "commline.sock"
  /// Held with `flock` for as long as a service uses the store, and by an uninstall that deletes it.
  public static let lockName = "commline.lock"
  /// While this file is there, no agent is started.
  public static let stopName = "autostart.stop"
  /// The folder of the runner inside the store folder, and every file it writes there.
  public static let startFolderName = "start"
  public static let startFileNames = [
    "lock", "journal", "journal.new", "state.json", "state.json.new", "start.log",
    "starter.token", "starter.token.new", "consent.json", "consent.json.new", "consent.lock",
  ]
  /// The folder of the session files inside it; every file there is the starter's.
  public static let sessionFolderName = "sessions"
}
