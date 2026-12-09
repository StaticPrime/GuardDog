import Foundation
import Security

/// An administrator's say-so, for the changes GuardDog's network filter makes only with one: asked for with macOS's own
/// dialog, and handed to the filter in the form it checks. The same as the app and helper's
/// (Shared/AdminAuthorization.swift), which this target doesn't compile, except that it returns what the body gives.
nonisolated enum AdminAuthorization {
    struct Canceled: Error {}

    enum Failure: Error, LocalizedError {
        case refused(OSStatus)

        var errorDescription: String? {
            switch self {
            case let .refused(status): "macOS didn’t give an administrator’s authorization (\(status))."
            }
        }
    }

    /// Asks for an administrator's name and password, then runs `body` with the authorization, which lasts until
    /// `body` is done. Throws `Canceled` when the person cancels.
    static func run<Result: Sendable>(right: String, prompt: String,
                                      _ body: @concurrent @Sendable (Data) async throws -> Result) async throws -> Result {
        let holder = try await Task.detached { try Holder(right: right, prompt: prompt) }.value
        defer { holder.free() }
        return try await body(holder.externalForm)
    }

    private nonisolated final class Holder: @unchecked Sendable {
        private var reference: AuthorizationRef?
        private(set) var externalForm = Data()

        init(right: String, prompt: String) throws {
            var created: AuthorizationRef?
            guard AuthorizationCreate(nil, nil, [], &created) == errAuthorizationSuccess, let created else {
                throw Failure.refused(errAuthorizationInternal)
            }
            reference = created
            let status = right.withCString { name -> OSStatus in
                var item = AuthorizationItem(name: name, valueLength: 0, value: nil, flags: 0)
                return withUnsafeMutablePointer(to: &item) { items in
                    var rights = AuthorizationRights(count: 1, items: items)
                    return kAuthorizationEnvironmentPrompt.withCString { key in
                        prompt.withCString { text in
                            var promptItem = AuthorizationItem(name: key, valueLength: strlen(text), value: UnsafeMutableRawPointer(mutating: text),
                                                               flags: 0)
                            return withUnsafeMutablePointer(to: &promptItem) { environmentItems in
                                var environment = AuthorizationEnvironment(count: 1, items: environmentItems)
                                return AuthorizationCopyRights(created, &rights, &environment, [.interactionAllowed, .extendRights, .preAuthorize], nil)
                            }
                        }
                    }
                }
            }
            guard status == errAuthorizationSuccess else {
                free()
                if status == errAuthorizationCanceled { throw Canceled() }
                throw Failure.refused(status)
            }
            var form = AuthorizationExternalForm()
            guard AuthorizationMakeExternalForm(created, &form) == errAuthorizationSuccess else {
                free()
                throw Failure.refused(errAuthorizationInternal)
            }
            externalForm = withUnsafeBytes(of: &form) { Data($0) }
        }

        func free() {
            if let reference { AuthorizationFree(reference, []) }
            reference = nil
        }

        deinit { free() }
    }
}
