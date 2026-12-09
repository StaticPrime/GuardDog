import Darwin
import Foundation
import GuardDogKit
import SystemConfiguration

/// What the filter reads about the Mac to tell whether a temporary rule still lasts: this boot, the programs running,
/// and the people logged in. Every read is cheap and safe from any thread.
final class SystemEnvironment: FilterEnvironment, @unchecked Sendable {
    let bootSession: String

    init() {
        bootSession = Self.sysctlString("kern.bootsessionuuid") ?? Self.bootTime() ?? UUID().uuidString
    }

    /// Whether a process with the instance's ID still runs. (Rules that last until an app quits are matched by its exact
    /// instance, so a later process given the same ID never gets its rules.)
    func isRunning(_ instance: ProcessInstance) -> Bool {
        kill(instance.pid, 0) == 0 || errno == EPERM
    }

    func loginSession(of userID: UInt32) -> LoginSession? {
        sessionInfo().first { $0.userID == userID }
    }

    func loginSessions() -> Set<String>? {
        let sessions = sessionInfo()
        return sessions.isEmpty ? nil : Set(sessions.map(\.sessionID))
    }

    /// The person at the Mac: who's logged in on its screen. Nil at the login window, or when it can't be told.
    func consoleUser() -> UInt32? {
        var uid: uid_t = 0
        guard let name = SCDynamicStoreCopyConsoleUser(nil, &uid, nil) as String?, name != "loginwindow", !name.isEmpty else { return nil }
        return uid
    }

    /// The login sessions macOS lists: each person logged in, on the screen or in the background.
    private func sessionInfo() -> [LoginSession] {
        guard let store = SCDynamicStoreCreate(nil, "GuardDog Filter" as CFString, nil, nil),
              let value = SCDynamicStoreCopyValue(store, "State:/Users/ConsoleUser" as CFString) as? [String: Any],
              let sessions = value["SessionInfo"] as? [[String: Any]] else { return [] }
        return sessions.compactMap { session in
            guard let user = (session["kCGSSessionUserIDKey"] as? NSNumber)?.uint32Value,
                  let id = (session["kCGSSessionIDKey"] as? NSNumber)?.intValue else { return nil }
            return LoginSession(userID: user, sessionID: "\(user)-\(id)")
        }
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let text = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return text.isEmpty ? nil : text
    }

    private static func bootTime() -> String? {
        var time = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &time, &size, nil, 0) == 0 else { return nil }
        return "boot-\(time.tv_sec)"
    }
}
