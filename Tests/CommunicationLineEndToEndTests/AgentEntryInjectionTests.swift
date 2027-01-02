import Foundation
import Testing

/// The sandbox rule lets an agent choose the environment of `commline-agent`, so no variable may
/// bring the agent's own code into the program that runs outside the sandbox.
struct AgentEntryInjectionTests {
  private static let library = """
    #include <fcntl.h>
    #include <stdlib.h>
    #include <unistd.h>
    __attribute__((constructor)) static void mark(void) {
      const char *path = getenv("MARK");
      if (path) { int file = open(path, O_CREAT | O_WRONLY, 0600); if (file >= 0) close(file); }
    }
    """

  @Test func test_anInsertedLibrary_isNotLoaded() async throws {
    let folder = ShortFolder()
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    let source = folder.url.appendingPathComponent("mark.c")
    let library = folder.url.appendingPathComponent("mark.dylib")
    let marker = folder.url.appendingPathComponent("loaded")
    try Data(Self.library.utf8).write(to: source)
    let compiler = try Child(
      URL(fileURLWithPath: "/usr/bin/xcrun"),
      ["clang", "-dynamiclib", source.path, "-o", library.path])
    try #require(await compiler.waitForExit() == 0, "the library: \(compiler.standardError)")

    let environment = ["DYLD_INSERT_LIBRARIES": library.path, "MARK": marker.path]

    let child = try Child(
      try builtExecutable("commline-agent"), ["--version"], environment: environment)

    #expect(await child.waitForExit() == 2, "the program ran and refused the line")
    #expect(
      !FileManager.default.fileExists(atPath: marker.path),
      "nothing of the inserted library ran")
    // The same variables do load the library into a program without the restriction.
    let other = try Child(
      try builtExecutable("commline"), ["--version"], environment: environment)
    #expect(await other.waitForExit() == 0, "the other program ran")
    #expect(FileManager.default.fileExists(atPath: marker.path), "and it took the library")
    withExtendedLifetime(folder) {}
  }

  @Test func test_theLoader_writesNoFileItIsAskedFor() async throws {
    let folder = ShortFolder()
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    let written = folder.url.appendingPathComponent("libraries")

    let environment = ["DYLD_PRINT_LIBRARIES": "1", "DYLD_PRINT_TO_FILE": written.path]

    let child = try Child(
      try builtExecutable("commline-agent"), ["--version"], environment: environment)

    #expect(await child.waitForExit() == 2, "the program ran and refused the line")
    #expect(!FileManager.default.fileExists(atPath: written.path), "the loader wrote nothing")
    let other = try Child(
      try builtExecutable("commline"), ["--version"], environment: environment)
    #expect(await other.waitForExit() == 0, "the other program ran")
    #expect(FileManager.default.fileExists(atPath: written.path), "and the loader wrote for it")
    withExtendedLifetime(folder) {}
  }
}
