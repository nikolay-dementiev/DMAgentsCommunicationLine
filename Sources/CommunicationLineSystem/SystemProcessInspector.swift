import CommunicationLineApplication
import Darwin

/// The process table could not be read.
public struct ProcessTableError: Error, CustomStringConvertible {
  public let code: Int32

  public var description: String {
    "cannot read the process table: \(String(cString: strerror(code)))"
  }
}

/// Reads the process table of the system.
public struct SystemProcessInspector: ProcessInspecting {
  public init() {}

  public func process(of id: Int32) throws -> RunningProcess? {
    // The table holds no process 0 or below that a client could be, and a query for 0 names the
    // kernel.
    guard id > 0 else { return nil }
    var query: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, id]
    var entry = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    guard sysctl(&query, u_int(query.count), &entry, &size, nil, 0) == 0 else {
      let code = errno
      if code == ESRCH { return nil }
      throw ProcessTableError(code: code)
    }
    // A query that names no process succeeds and writes nothing.
    guard size > 0, entry.kp_proc.p_pid == id, entry.kp_proc.p_stat != SZOMB else { return nil }
    let start = entry.kp_proc.p_un.__p_starttime
    return RunningProcess(
      startMilliseconds: Int64(start.tv_sec) * 1000 + Int64(start.tv_usec) / 1000,
      userID: entry.kp_eproc.e_ucred.cr_uid)
  }
}
