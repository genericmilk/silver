import Foundation

/// Machine-readable push output identifies the actual destination, including custom push URLs.
struct GitPushTarget {
    let remote: String
    let ref: String
    let rejected: Bool
    let stale: Bool

    init?(output: String, branch: String) {
        let lines = output.split(separator: "\n")
        let remotes = lines.filter { $0.hasPrefix("To ") }.map { String($0.dropFirst(3)) }
        let entries = lines.compactMap { line -> (String, String, String)? in
            let fields = line.split(separator: "\t")
            guard fields.count == 3 else { return nil }
            let refs = fields[1].split(separator: ":")
            guard refs.count == 2, refs[0] == branch || refs[0] == "HEAD", refs[1].hasPrefix("refs/heads/") else { return nil }
            return (String(fields[0]), String(refs[1]), String(fields[2]))
        }
        guard remotes.count == 1, entries.count == 1, let remote = remotes.first, let entry = entries.first else { return nil }
        self.remote = remote
        ref = entry.1
        rejected = entry.0 == "!"
        stale = rejected && ["[rejected] (non-fast-forward)", "[rejected] (fetch first)"].contains(entry.2)
    }
}

struct GitLargeFileRecovery {
    let repository: GitRepository
    static let limit = 100 * 1_024 * 1_024

    static func isRejection(_ message: String) -> Bool {
        message.contains("GH001: Large files detected") && message.contains("exceeds GitHub's file size limit")
    }

    func migrate(branch: String, remote: String) async throws {
        try await repository.requireFinishedOperation()
        guard (try? await repository.run(["lfs", "version"])) != nil else {
            throw GitFailure("This copy of Silver is missing Git LFS. Reinstall Silver to enable automatic large-file recovery. Your commit and files are unchanged.")
        }
        let namespace = "refs/silver/lfs-remote/" + UUID().uuidString.lowercased() + "/"
        do {
            // Fetch branches and tags into private refs. Never rely on stale tracking refs
            // when deciding which commits have already been published elsewhere.
            var remotes = Set([remote])
            let names = try await repository.run(["remote"]).split(separator: "\n")
            for name in names {
                let address = try await repository.run(["remote", "get-url", String(name)]).trimmingCharacters(in: .whitespacesAndNewlines)
                remotes.insert(address)
            }
            for (index, address) in remotes.sorted().enumerated() {
                let prefix = namespace + String(index)
                _ = try await repository.run(["fetch", "--no-tags", "--", address,
                    "+refs/heads/*:" + prefix + "/heads/*", "+refs/tags/*:" + prefix + "/tags/*"])
            }
            let refs = try await repository.run(["for-each-ref", "--format=%(refname)", namespace]).split(separator: "\n").map(String.init)
            // Non-commit tags cannot protect any commit history and aren't migration inputs.
            var published: [String] = []
            for ref in refs where (try? await repository.run(["rev-parse", "--verify", ref + "^{commit}"])) != nil { published.append(ref) }
            try await convert(branch: branch, published: published)
            try await removeRefs(namespace)
        } catch {
            try? await removeRefs(namespace)
            throw error
        }
    }

    private func convert(branch: String, published: [String]) async throws {
        guard try await hasOversizedBlobs(branch: branch, excluding: published) else {
            throw GitFailure("The large file could not be isolated to unpublished commits. Your history and files were left unchanged. Move it to Git LFS manually before pushing again.")
        }
        let original = try await repository.run(["rev-parse", branch]).trimmingCharacters(in: .whitespacesAndNewlines)
        // Migrate in a disposable shared clone. LFS can update other refs pointing at a
        // rewritten commit, so it must never run against the user's branches or tags.
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("Silver LFS " + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let root = try await repository.root()
        _ = try await GitRunner.run(["clone", "--shared", "--no-checkout", "--single-branch", "--branch", String(branch.dropFirst("refs/heads/".count)), "--", root.path, temporary.path])
        let staging = GitRepository(url: temporary)
        _ = try await staging.run(["lfs", "install", "--local", "--skip-smudge", "--skip-repo"])
        _ = try await staging.run(["-c", "core.hooksPath=/dev/null", "checkout", "--force", String(branch.dropFirst("refs/heads/".count))])
        var exclusions: [String] = []
        for ref in published {
            exclusions.append(try await repository.run(["rev-parse", ref + "^{commit}"]).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        _ = try await staging.run(["lfs", "migrate", "import", "--yes", "--skip-fetch",
            "--above=\(Self.limit)", "--include-ref=" + branch] + exclusions.map { "--exclude-ref=" + $0 })
        guard try await !GitLargeFileRecovery(repository: staging).hasOversizedBlobs(branch: branch, excluding: exclusions) else {
            throw GitFailure("Some large files could not be converted. Your original history and files are unchanged.")
        }
        let rewritten = try await staging.run(["rev-parse", branch]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard try await repository.run(["rev-parse", branch]).trimmingCharacters(in: .whitespacesAndNewlines) == original else {
            throw GitFailure("The branch changed while preparing large-file recovery. Push again to retry.")
        }
        let backup = "refs/silver/backups/lfs/" + UUID().uuidString.lowercased()
        _ = try await repository.run(["update-ref", backup, original])
        let stash = try await repository.preserveSyncWork()
        do {
            guard try await repository.run(["status", "--porcelain=v1", "-z"]).isEmpty else {
                throw GitFailure("Finish changes in submodules before converting large files.")
            }
            _ = try await repository.run(["lfs", "install", "--local", "--skip-repo"])
            // Install the standard hook when possible, preserving any existing custom hook.
            _ = try? await repository.run(["lfs", "install", "--local"])
            try await copyLFSObjects(from: staging)
            _ = try await repository.run(["fetch", "--no-tags", "--", temporary.path, branch])
            _ = try await repository.run(["reset", "--hard", rewritten])
            _ = try await repository.run(["lfs", "checkout"])
        } catch {
            let migrationError = error
            do {
                _ = try await repository.run(["reset", "--hard", original])
                try await repository.restoreSyncWork(stash)
            } catch {
                throw GitFailure("Large-file recovery stopped. Your original commits are preserved at \(backup)."
                    + (stash.map { " Your uncommitted work is preserved in stash \($0)." } ?? "") + "\n\n" + error.localizedDescription)
            }
            throw GitFailure("Large-file recovery was cancelled and your work was restored.\n\n" + migrationError.localizedDescription)
        }
        try await repository.restoreSyncWork(stash)
    }

    private func copyLFSObjects(from staging: GitRepository) async throws {
        func mediaDirectory(_ git: GitRepository) async throws -> URL {
            let environment = try await git.run(["lfs", "env"])
            guard let line = environment.split(separator: "\n").first(where: { $0.hasPrefix("LocalMediaDir=") }) else {
                throw GitFailure("The Git LFS storage directory could not be found.")
            }
            return URL(fileURLWithPath: String(line.dropFirst("LocalMediaDir=".count)))
        }
        let source = try await mediaDirectory(staging)
        let destination = try await mediaDirectory(repository)
        try copyMediaDirectory(source: source, destination: destination)
    }

    private func copyMediaDirectory(source: URL, destination: URL) throws {
        let manager = FileManager.default
        guard let entries = manager.enumerator(at: source, includingPropertiesForKeys: [.isRegularFileKey]) else { return }
        for case let file as URL in entries where try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            let relative = String(file.path.dropFirst(source.path.count + 1))
            let target = destination.appendingPathComponent(relative)
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !manager.fileExists(atPath: target.path) { try manager.copyItem(at: file, to: target) }
        }
    }

    private func hasOversizedBlobs(branch: String, excluding refs: [String]) async throws -> Bool {
        let objects = try await repository.run(["rev-list", "--objects", "--no-object-names", branch, "--not"] + refs)
        let sizes = try await GitRunner.run(["cat-file", "--batch-check"], at: repository.url, input: Data(objects.utf8))
        return sizes.split(separator: "\n").contains { line in
            let fields = line.split(separator: " ")
            return fields.count == 3 && fields[1] == "blob" && (Int(fields[2]) ?? 0) > Self.limit
        }
    }

    private func removeRefs(_ namespace: String) async throws {
        let refs = try await repository.run(["for-each-ref", "--format=%(refname)", namespace]).split(separator: "\n")
        let commands = refs.map { "delete " + $0 + "\n" }.joined()
        _ = try await GitRunner.run(["update-ref", "--stdin"], at: repository.url, input: Data(commands.utf8))
    }
}
