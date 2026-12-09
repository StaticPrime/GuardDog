import Foundation
import os

/// The processes the filter has already identified, by audit token, so each process's signature is checked once. An
/// audit token includes its process ID's version, so a new process that reuses an old one's ID is never taken for it.
/// When it's full, the entries used longest ago go first. Safe from any thread.
public final class IdentityCache: Sendable {
    private struct Entry {
        var process: ResolvedProcess
        var lastUsed: UInt64
    }

    private struct State {
        var entries: [AuditToken: Entry] = [:]
        var clock: UInt64 = 0
        var hits = 0
        var misses = 0
    }

    public let capacity: Int
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init(capacity: Int = 2048) {
        self.capacity = max(1, capacity)
    }

    public func lookup(_ token: AuditToken) -> ResolvedProcess? {
        state.withLock { state in
            state.clock += 1
            guard var entry = state.entries[token] else {
                state.misses += 1
                return nil
            }
            state.hits += 1
            entry.lastUsed = state.clock
            state.entries[token] = entry
            return entry.process
        }
    }

    public func store(_ process: ResolvedProcess, for token: AuditToken) {
        state.withLock { state in
            state.clock += 1
            state.entries[token] = Entry(process: process, lastUsed: state.clock)
            if state.entries.count > capacity {
                // A quarter at a time, so a full cache isn't trimmed on every new process.
                let excess = state.entries.count - capacity * 3 / 4
                let oldest = state.entries.sorted { $0.value.lastUsed < $1.value.lastUsed }.prefix(excess).map(\.key)
                for key in oldest { state.entries.removeValue(forKey: key) }
            }
        }
    }

    public var count: Int { state.withLock { $0.entries.count } }

    /// How many lookups found an entry, and how many didn't.
    public var statistics: (hits: Int, misses: Int) { state.withLock { ($0.hits, $0.misses) } }
}
