import Foundation

/// Where the programs of the build under test are. A test runner is started with the path of the
/// test bundle, and a package build puts its programs in the folder beside that bundle, whatever
/// scratch folder the build used.
public enum BuiltProducts {
  /// The executable `name` in the products folder of the running test bundle, or nil.
  public static func program(_ name: String) -> String? {
    let candidates = CommandLine.arguments + Bundle.allBundles.map(\.bundlePath)
    for argument in candidates where argument.contains(".xctest") {
      var url = URL(fileURLWithPath: argument)
      while url.pathExtension != "xctest", url.path != "/" { url.deleteLastPathComponent() }
      let candidate = url.deletingLastPathComponent().appendingPathComponent(name).path
      if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
    }
    return nil
  }
}
