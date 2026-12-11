import Foundation

/// Thrown by the Git command that a user cancelled.
public struct GitInterrupted: LocalizedError, Sendable {
    public init() {}
    public var errorDescription: String? { "The operation was cancelled." }
}

/// Lets the user stop a running operation by interrupting the Git command it's waiting on.
///
/// Only the command running when you cancel is interrupted (or the next one to start, if none
/// is running at that moment). It fails with `GitInterrupted` through the operation's usual
/// error path, so recovery steps such as restoring a stash still run afterwards.
public final class GitInterruption: @unchecked Sendable {
    /// The interruption that Git commands started in this task listen to.
    @TaskLocal public static var current: GitInterruption?

    private let lock = NSLock()
    private var running: [ObjectIdentifier: Process] = [:]
    private var interrupted: Set<ObjectIdentifier> = []
    private var pending = false

    public init() {}

    public func interrupt() {
        lock.lock(); defer { lock.unlock() }
        if running.isEmpty { pending = true; return }
        for (id, process) in running {
            interrupted.insert(id)
            Self.signal(process)
        }
    }

    /// Call right after the process starts.
    func started(_ process: Process) {
        lock.lock(); defer { lock.unlock() }
        let id = ObjectIdentifier(process)
        running[id] = process
        if pending {
            pending = false
            interrupted.insert(id)
            Self.signal(process)
        }
    }

    /// Call after the process exits. Returns whether the command should report that it was cancelled.
    func finished(_ process: Process) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let id = ObjectIdentifier(process)
        running[id] = nil
        guard interrupted.remove(id) != nil else { return false }
        // The command finished before the signal landed, so stop at the next one instead.
        if process.terminationStatus == 0 { pending = true; return false }
        return true
    }

    /// Git cleans up its lock files on SIGINT. Signalling the whole group also stops helpers such as Git LFS.
    private static func signal(_ process: Process) {
        let pid = process.processIdentifier
        guard pid > 0, process.isRunning else { return }
        if getpgid(pid) == pid { kill(-pid, SIGINT) } else { process.interrupt() }
    }
}
