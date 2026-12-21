import AgentMailApplication
import Darwin
import Foundation

/// Runs a child in a process group of its own and ends the whole group with it: at the deadline,
/// on cancellation, and after the child has exited, so nothing it started outlives the call. A
/// read that may have missed the end of the output is reported as cut.
public struct ProcessGroupRunner: ProcessRunner {
  public struct Fault: Error, CustomStringConvertible {
    public let description: String
  }

  /// How long the pipes may stay open once the group has ended: only a descendant that left the
  /// group can still hold one.
  private static let drainLimit: TimeInterval = 0.5

  private let groups: ProcessGroups

  public init(groups: ProcessGroups) {
    self.groups = groups
  }

  public func run(_ spec: ProcessSpec, timeout: Duration) async throws -> ProcessResult {
    let out = try Pipe.make()
    let err: (read: Int32, write: Int32)
    do {
      err = try Pipe.make()
    } catch {
      close(out.read)
      close(out.write)
      throw error
    }
    let child: pid_t
    do {
      child = try groups.start { try spawn(spec, out: out.write, err: err.write) }
    } catch {
      for descriptor in [out.read, out.write, err.read, err.write] { close(descriptor) }
      throw error
    }
    close(out.write)
    close(err.write)
    let outReader = PipeReader(out.read, limit: spec.outputLimit)
    let errReader = PipeReader(err.read, limit: spec.outputLimit)
    let state = ChildState(child)
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        Thread.detachNewThread { [groups] in
          let status = state.wait(timeout: timeout, groups: groups)
          let end = Date().addingTimeInterval(Self.drainLimit)
          let outEnded = outReader.wait(until: end)
          let errEnded = errReader.wait(until: end)
          continuation.resume(
            returning: ProcessResult(
              status: status, stdout: outReader.data, stderr: errReader.data,
              timedOut: state.timedOut,
              truncated: outReader.cut || errReader.cut || !outEnded || !errEnded))
        }
      }
    } onCancel: {
      state.stop()
    }
  }

  private func spawn(_ spec: ProcessSpec, out: Int32, err: Int32) throws -> pid_t {
    var actions: posix_spawn_file_actions_t?
    var attributes: posix_spawnattr_t?
    posix_spawn_file_actions_init(&actions)
    posix_spawnattr_init(&attributes)
    defer {
      posix_spawn_file_actions_destroy(&actions)
      posix_spawnattr_destroy(&attributes)
    }
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_adddup2(&actions, out, 1)
    posix_spawn_file_actions_adddup2(&actions, err, 2)
    // The child starts as from a shell: nothing blocked and nothing ignored. The thread that
    // spawns blocks most signals, and a child would inherit that.
    var defaults = sigset_t()
    sigfillset(&defaults)
    posix_spawnattr_setsigdefault(&attributes, &defaults)
    var mask = sigset_t()
    sigemptyset(&mask)
    posix_spawnattr_setsigmask(&attributes, &mask)
    posix_spawnattr_setpgroup(&attributes, 0)
    // Only the three descriptors above reach the child.
    posix_spawnattr_setflags(
      &attributes,
      Int16(
        POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
          | POSIX_SPAWN_CLOEXEC_DEFAULT))
    let arguments = ([spec.executable] + spec.arguments).map { strdup($0) } + [nil]
    let environment = spec.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer { (arguments + environment).forEach { free($0) } }
    var child = pid_t()
    let code = posix_spawn(
      &child, spec.executable, &actions, &attributes, arguments, environment)
    guard code == 0 else {
      throw Fault(
        description: "cannot start \(spec.executable): \(String(cString: strerror(code)))")
    }
    return child
  }
}

extension Pipe {
  fileprivate static func make() throws -> (read: Int32, write: Int32) {
    var descriptors: [Int32] = [0, 0]
    guard Darwin.pipe(&descriptors) == 0 else {
      throw ProcessGroupRunner.Fault(description: "no pipe: \(String(cString: strerror(errno)))")
    }
    _ = fcntl(descriptors[0], F_SETFD, FD_CLOEXEC)
    _ = fcntl(descriptors[1], F_SETFD, FD_CLOEXEC)
    return (descriptors[0], descriptors[1])
  }
}
