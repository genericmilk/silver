import Foundation
import Testing
@testable import SilverCore

/// A Git command that keeps running until it's stopped.
private let slowCommand = ["-c", "alias.slow=!sleep 30", "slow"]

@Test func cancellingStopsTheRunningCommand() async throws {
    let interruption = GitInterruption()
    let started = ContinuousClock.now
    await GitInterruption.$current.withValue(interruption) {
        Task { try? await Task.sleep(for: .milliseconds(500)); interruption.interrupt() }
        await #expect(throws: GitInterrupted.self) { try await GitRunner.run(slowCommand) }
    }
    #expect(ContinuousClock.now - started < .seconds(10))
}

@Test func cancellingBetweenCommandsStopsOnlyTheNextOne() async throws {
    let interruption = GitInterruption()
    interruption.interrupt()
    try await GitInterruption.$current.withValue(interruption) {
        await #expect(throws: GitInterrupted.self) { try await GitRunner.run(slowCommand) }
        // Recovery steps that follow a cancelled command still run.
        let version = try await GitRunner.run(["--version"])
        #expect(version.hasPrefix("git version"))
    }
}

@Test func commandsOutsideAnOperationIgnoreOtherInterruptions() async throws {
    GitInterruption().interrupt()
    let version = try await GitRunner.run(["--version"])
    #expect(version.hasPrefix("git version"))
}
