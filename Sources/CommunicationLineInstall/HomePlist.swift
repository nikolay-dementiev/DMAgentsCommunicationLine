import Foundation

/// The plist of a home does not start the service of that home, or does not say what it starts.
public struct UnfitHomePlist: Error, Equatable, CustomStringConvertible {
  public enum Fault: Equatable, Sendable {
    /// What of the file could not be read.
    case unreadable(String)
    /// The program launchd would start and the store it would hand to it.
    case startsAnother(program: String, store: String)
  }

  public let plist: String
  public let home: String
  public let fault: Fault

  public var description: String {
    "the plist \(plist) \(finding); this home is \(home), so nothing was changed. Run "
      + "`commline install --home \(OtherHomeService.shellQuoted(home))` to rewrite the plist, "
      + "then run this command again"
  }

  private var finding: String {
    switch fault {
    case .unreadable(let what): return "cannot be used: \(what)"
    case .startsAnother(let program, let store):
      return "starts program \(program) on store \(store), which is not the service of this home"
    }
  }
}

/// The plist of a home as it is on disk. Loading it starts whatever it names, so whoever loads a
/// plist that it did not just write reads it first.
struct HomePlist {
  let layout: HostLayout

  /// - Throws: `UnfitHomePlist` unless launchd would start the service of this home on its store.
  func requireStartsThisHome() throws {
    let fields = try read()
    guard let arguments = fields["ProgramArguments"] as? [String], arguments.count == 2,
      arguments.allSatisfy(Self.isAbsolute)
    else { throw unreadable("its ProgramArguments is missing or is not two absolute paths") }
    // launchd starts `Program`, where there is one, in place of the first argument.
    var programs = [arguments[0]]
    if let named = fields["Program"] {
      guard let path = named as? String, Self.isAbsolute(path) else {
        throw unreadable("its Program is not an absolute path")
      }
      programs.insert(path, at: 0)
    }
    let store = arguments[1]
    let other = programs.first { !HomeService.isSameFile($0, layout.serviceBinary) }
    guard other == nil, HomeService.isSameFile(store, layout.storeFolder) else {
      throw refusal(.startsAnother(program: other ?? programs[0], store: store))
    }
  }

  private func read() throws -> [String: Any] {
    let data: Data
    do {
      data = try Data(contentsOf: layout.plistURL)
    } catch {
      throw unreadable("it could not be read (\(error.localizedDescription))")
    }
    let contents: Any
    do {
      contents = try PropertyListSerialization.propertyList(from: data, format: nil)
    } catch {
      throw unreadable("it is not a property list (\(error.localizedDescription))")
    }
    guard let fields = contents as? [String: Any] else {
      throw unreadable("it is not a dictionary")
    }
    return fields
  }

  /// A relative path would be resolved against the folder the command happens to run in.
  private static func isAbsolute(_ path: String) -> Bool { path.hasPrefix("/") }

  private func unreadable(_ what: String) -> UnfitHomePlist { refusal(.unreadable(what)) }

  private func refusal(_ fault: UnfitHomePlist.Fault) -> UnfitHomePlist {
    UnfitHomePlist(plist: layout.plistURL.path, home: layout.home.path, fault: fault)
  }
}
