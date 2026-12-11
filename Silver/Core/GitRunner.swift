import Foundation

/// Executes argument arrays directly. Repository paths and branch names never enter a shell.
public enum GitRunner {
    public static func run(_ arguments: [String], at directory: URL? = nil, input: Data? = nil, progress: (@Sendable (String) async -> Void)? = nil) async throws -> String {
        String(decoding: try await runData(arguments, at: directory, input: input, progress: progress), as: UTF8.self)
    }

    public static func runData(_ arguments: [String], at directory: URL? = nil, maximumBytes: Int? = nil, input: Data? = nil, progress: (@Sendable (String) async -> Void)? = nil) async throws -> Data {
        // Task-locals don't reach detached tasks, so capture the interruption first.
        let interruption = GitInterruption.current
        return try await Task.detached(priority: .userInitiated) {
            let outputDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: outputDirectory) }
            let stdout = outputDirectory.appendingPathComponent("stdout")
            let stderr = outputDirectory.appendingPathComponent("stderr")
            FileManager.default.createFile(atPath: stdout.path, contents: nil)
            FileManager.default.createFile(atPath: stderr.path, contents: nil)
            let outHandle = try FileHandle(forWritingTo: stdout)
            let errHandle = try FileHandle(forWritingTo: stderr)
            defer { try? outHandle.close(); try? errHandle.close() }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["--no-pager", "-c", "core.quotepath=false", "-c", "color.ui=false"] + arguments
            process.currentDirectoryURL = directory
            var environment = ProcessInfo.processInfo.environment
            environment["GIT_TERMINAL_PROMPT"] = "0"
            environment["GIT_EDITOR"] = "/usr/bin/true"
            environment["GIT_PAGER"] = "cat"
            let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers").path
            environment["PATH"] = helpers + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:" + (environment["PATH"] ?? "")
            if progress != nil { environment["GIT_LFS_FORCE_PROGRESS"] = "1" }
            process.environment = environment
            var inputHandle: FileHandle?
            if let input {
                let stdin = outputDirectory.appendingPathComponent("stdin")
                try input.write(to: stdin)
                inputHandle = try FileHandle(forReadingFrom: stdin)
            }
            defer { try? inputHandle?.close() }
            process.standardInput = inputHandle ?? FileHandle.nullDevice
            process.standardOutput = outHandle
            process.standardError = errHandle
            try process.run()
            interruption?.started(process)
            if let progress {
                let outReader = try FileHandle(forReadingFrom: stdout)
                let errReader = try FileHandle(forReadingFrom: stderr)
                defer { try? outReader.close(); try? errReader.close() }
                var outPending = Data()
                var errPending = Data()
                while process.isRunning {
                    await readProgress(from: outReader, pending: &outPending, progress: progress)
                    await readProgress(from: errReader, pending: &errPending, progress: progress)
                    // Continue draining even if the caller is cancelled: the running Git process
                    // still owns its output files until it has exited.
                    try? await Task.sleep(for: .milliseconds(100))
                }
                await readProgress(from: outReader, pending: &outPending, flush: true, progress: progress)
                await readProgress(from: errReader, pending: &errPending, flush: true, progress: progress)
            } else {
                process.waitUntilExit()
            }
            if interruption?.finished(process) == true { throw GitInterrupted() }
            guard process.terminationStatus == 0 else {
                let message = String(decoding: try Data(contentsOf: stderr), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let output = String(decoding: try Data(contentsOf: stdout), as: UTF8.self)
                throw GitFailure(message.isEmpty ? "Git exited with status \(process.terminationStatus)." : message, standardOutput: output)
            }
            if let maximumBytes {
                let size = try stdout.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= maximumBytes else { throw GitFailure("This file exceeds the 128 MB preview limit.") }
            }
            return try Data(contentsOf: stdout)
        }.value
    }

    /// Git rewrites progress with carriage returns; retain incomplete UTF-8 records between reads.
    private static func readProgress(from handle: FileHandle, pending: inout Data, flush: Bool = false,
                                     progress: @Sendable (String) async -> Void) async {
        pending.append(handle.readDataToEndOfFile())
        while let end = pending.firstIndex(where: { $0 == 10 || $0 == 13 }) {
            let line = String(decoding: pending[..<end], as: UTF8.self)
            pending.removeSubrange(...end)
            if !line.isEmpty { await progress(line) }
        }
        if flush, !pending.isEmpty {
            await progress(String(decoding: pending, as: UTF8.self))
            pending.removeAll()
        }
    }
}
