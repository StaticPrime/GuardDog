import Foundation
import GuardDogKit
import os
import PuggleUpdate

/// Takes GuardDog Helper's launch agent out of macOS for Help ▸ Uninstall GuardDog…: stops the helper for everyone logged
/// in and removes `GuardDogBundles.helperAgentPath`, and removes the guarddog command's link from /usr/local/bin.
/// Uninstalling is the only way to stop the helper for good. Both are root's, and the app's sandbox can't reach them, so
/// the update installer service removes them (see `HelperAgentRemoving`), once macOS has asked for an administrator's
/// password.
enum HelperAgentRemover {
    struct Failure: LocalizedError {
        var errorDescription: String?
    }

    private static let log = Logger(subsystem: "com.pugglesoft.GuardDog", category: "Setup")

    /// Asks for an administrator's password, then removes the launch agent and the command's link. Throws
    /// `AdminAuthorization.Canceled`-style cancellation as `CancellationError` when the person closes the password
    /// dialog. Asks nothing when neither is installed.
    static func remove() async throws {
        let prompt = "GuardDog is being uninstalled. Enter an administrator’s password to remove GuardDog Helper and the guarddog command from this Mac."
        let answer = await ask(prompt: prompt)
        switch UpdateInstallError(rawValue: answer.error) ?? .failed {
        case .none:
            log.info("GuardDog Helper’s launch agent is removed")
        case .cancelled:
            log.info("Administrator’s password not given: GuardDog Helper’s launch agent not removed")
            throw CancellationError()
        default:
            log.error("GuardDog Helper’s launch agent not removed: \(answer.message ?? "no reason given", privacy: .public)")
            throw Failure(errorDescription: answer.message ?? "GuardDog Helper couldn’t be removed.")
        }
    }

    /// Asks the update installer service to remove the agent, and waits for its answer: an `UpdateInstallError` code and
    /// what went wrong.
    private static func ask(prompt: String) async -> Answer {
        let connection = NSXPCConnection(serviceName: UpdateInstallerService.name(forApp: Bundle.main.bundleIdentifier ?? ""))
        connection.remoteObjectInterface = HelperAgentRemovingService.interface
        connection.resume()
        defer { connection.invalidate() }
        return await withCheckedContinuation { continuation in
            let once = Once(continuation)
            let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable error in
                once.resume(Answer(error: UpdateInstallError.unavailable.rawValue,
                                   message: "GuardDog’s installer service couldn’t be reached. \(error.localizedDescription)"))
            } as? HelperAgentRemoving
            guard let proxy else {
                once.resume(Answer(error: UpdateInstallError.unavailable.rawValue, message: "GuardDog’s installer service couldn’t be reached."))
                return
            }
            proxy.removeHelperAgent(prompt: prompt) { @Sendable error, message in
                once.resume(Answer(error: error, message: message))
            }
        }
    }

    private nonisolated struct Answer: Sendable {
        let error: Int
        let message: String?
    }

    /// Resumes the continuation once: with the service's answer or the connection's error, whichever comes first. XPC
    /// answers on its own queues.
    private nonisolated final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Answer, Never>?

        init(_ continuation: CheckedContinuation<Answer, Never>) { self.continuation = continuation }

        func resume(_ answer: Answer) {
            lock.withLock { () -> CheckedContinuation<Answer, Never>? in defer { continuation = nil }; return continuation }?.resume(returning: answer)
        }
    }
}
