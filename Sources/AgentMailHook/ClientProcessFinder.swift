import Darwin

/// How the hook looks at the processes above it.
public protocol ProcessAncestry: Sendable {
  func parent(of pid: Int32) -> Int32?
  func executablePath(of pid: Int32) -> String?
}

/// Finds the process of the client above a hook. A process is accepted only when the name of its
/// executable is one the client is known by: arguments never identify it, and a plain `node`
/// cannot be told from another one.
public enum ClientProcessFinder {
  public static func find(from start: Int32, client: ClientKind, ancestry: any ProcessAncestry)
    -> Int32?
  {
    let names = ClientSpec.of(client).executableNames
    var seen: Set<Int32> = []
    var current = start
    for _ in 0..<HookLimits.ancestorDepth {
      guard current > 1, seen.insert(current).inserted else { return nil }
      if let path = ancestry.executablePath(of: current),
        let last = path.split(separator: "/").last, names.contains(String(last))
      {
        return current
      }
      guard let next = ancestry.parent(of: current) else { return nil }
      current = next
    }
    return nil
  }
}

/// The processes of this machine, read with `libproc`.
public struct SystemProcessAncestry: ProcessAncestry {
  public init() {}

  public func parent(of pid: Int32) -> Int32? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    return Int32(info.pbi_ppid)
  }

  public func executablePath(of pid: Int32) -> String? {
    var buffer = [UInt8](repeating: 0, count: 4 * 1024)
    let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
    guard length > 0 else { return nil }
    return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
  }
}
