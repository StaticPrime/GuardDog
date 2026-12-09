import Foundation

/// GuardDog's history of connections, in an SQLite database the filter keeps:
///
/// - every connection, one row each, for the last week (the log, and the processes and rules behind each host);
/// - traffic and connections minute by minute for the last month, and hour by hour for as long as Settings says (the
///   chart, and the list and map for a time in the past);
/// - the addresses, ports and protocols each host was reached at.
///
/// A host is one app's connections to one name (or address), one way, as the Monitor lists it. Times are kept as
/// seconds since 1970. It isn't safe to use from two threads at once: the filter keeps it on one queue.
public final class HistoryStore {
    private let database: SQLiteDatabase
    private let clock: @Sendable () -> Date
    private var appIDs: [String: Int64] = [:]
    private var appsByID: [Int64: ProcessIdentity] = [:]
    private var hostIDs: [HostKey: Int64] = [:]
    private var hostsByID: [Int64: HostKey] = [:]
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    /// Connections are kept a week, minutes a month; hours as long as the retention says.
    public static let connectionDays = 7
    public static let minuteDays = 31

    /// Opens the history in a file, or in memory when `file` is nil.
    public init(file: URL?, clock: @escaping @Sendable () -> Date = { Date() }) throws {
        database = try SQLiteDatabase(file: file)
        self.clock = clock
        try database.execute("""
            CREATE TABLE IF NOT EXISTS apps(id INTEGER PRIMARY KEY, key TEXT NOT NULL UNIQUE, identity BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS hosts(id INTEGER PRIMARY KEY, app INTEGER NOT NULL, direction INTEGER NOT NULL,
                name TEXT NOT NULL, UNIQUE(app, direction, name));
            CREATE TABLE IF NOT EXISTS connections(flow TEXT PRIMARY KEY, host INTEGER NOT NULL, via TEXT, started REAL NOT NULL,
                ended REAL, address TEXT, port INTEGER, transport TEXT NOT NULL, sent INTEGER NOT NULL DEFAULT 0,
                received INTEGER NOT NULL DEFAULT 0, action TEXT NOT NULL, reason TEXT NOT NULL, rule TEXT) WITHOUT ROWID;
            CREATE INDEX IF NOT EXISTS connections_started ON connections(started);
            CREATE INDEX IF NOT EXISTS connections_host ON connections(host, started);
            CREATE TABLE IF NOT EXISTS minutes(minute INTEGER NOT NULL, host INTEGER NOT NULL, sent INTEGER NOT NULL,
                received INTEGER NOT NULL, connections INTEGER NOT NULL, denied INTEGER NOT NULL, PRIMARY KEY(minute, host)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS hours(hour INTEGER NOT NULL, host INTEGER NOT NULL, sent INTEGER NOT NULL,
                received INTEGER NOT NULL, connections INTEGER NOT NULL, denied INTEGER NOT NULL, PRIMARY KEY(hour, host)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS addresses(host INTEGER NOT NULL, address TEXT NOT NULL, port INTEGER NOT NULL,
                transport TEXT NOT NULL, last INTEGER NOT NULL, PRIMARY KEY(host, address, port, transport)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS users(host INTEGER NOT NULL, user INTEGER NOT NULL, PRIMARY KEY(host, user)) WITHOUT ROWID;
            """)
        try database.query("SELECT id, key, identity FROM apps") { row in
            guard let key = row.text(1), let data = row.blob(2), let identity = try? decoder.decode(ProcessIdentity.self, from: data) else { return }
            appIDs[key] = row.integer(0)
            appsByID[row.integer(0)] = identity
        }
        let keysByID = Dictionary(uniqueKeysWithValues: appIDs.map { ($0.value, $0.key) })
        try database.query("SELECT id, app, direction, name FROM hosts") { row in
            guard let app = keysByID[row.integer(1)], let name = row.text(3) else { return }
            let key = HostKey(app: app, direction: row.int(2) == 1 ? .incoming : .outgoing, name: name)
            hostIDs[key] = row.integer(0)
            hostsByID[row.integer(0)] = key
        }
    }

    // MARK: Writing

    /// Writes what happened since the last batch, all at once.
    public func write(_ batch: HistoryBatch) throws {
        guard !batch.isEmpty else { return }
        try database.transaction {
            for (key, identity) in batch.apps { try app(key, identity) }
            for started in batch.started {
                let facts = started.facts
                let host = try host(HostKey(facts), identity: facts.app)
                try database.run("""
                    INSERT OR IGNORE INTO connections(flow, host, via, started, ended, address, port, transport, action, reason, rule)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, [.text(facts.id.uuidString), .integer(host), .optionalText(facts.via?.displayName), .real(facts.started.timeIntervalSince1970),
                          started.verdict.action == .denied ? .real(facts.started.timeIntervalSince1970) : .null,
                          .optionalText(facts.remote?.address), facts.remote.map { .int(Int($0.port)) } ?? .null, .text(facts.transport.rawValue),
                          .text(started.verdict.action.rawValue), .text(started.verdict.reason.rawValue), .optionalText(started.verdict.ruleID?.uuidString)])
                if let remote = facts.remote {
                    try database.run("""
                        INSERT INTO addresses(host, address, port, transport, last) VALUES (?, ?, ?, ?, ?)
                        ON CONFLICT(host, address, port, transport) DO UPDATE SET last = max(last, excluded.last)
                        """, [.integer(host), .text(remote.address), .int(Int(remote.port)), .text(facts.transport.rawValue),
                              .integer(Int64(facts.started.timeIntervalSince1970))])
                }
                if let user = facts.userID {
                    try database.run("INSERT OR IGNORE INTO users(host, user) VALUES (?, ?)", [.integer(host), .int(Int(user))])
                }
            }
            for (id, change) in batch.changes {
                try database.run("""
                    UPDATE connections SET sent = max(sent, ?), received = max(received, ?), ended = coalesce(?, ended),
                        action = coalesce(?, action), reason = coalesce(?, reason), rule = coalesce(?, rule) WHERE flow = ?
                    """, [.integer(Int64(clamping: change.sent)), .integer(Int64(clamping: change.received)),
                          change.ended.map { .real($0.timeIntervalSince1970) } ?? .null,
                          .optionalText(change.verdict?.action.rawValue), .optionalText(change.verdict?.reason.rawValue),
                          .optionalText(change.verdict?.ruleID?.uuidString), .text(id.uuidString)])
            }
            for (minute, hosts) in batch.minutes {
                for (key, counts) in hosts {
                    let host = try host(key, identity: batch.apps[key.app])
                    for (table, column, time) in [("minutes", "minute", minute), ("hours", "hour", minute / 60)] {
                        try database.run("""
                            INSERT INTO \(table)(\(column), host, sent, received, connections, denied) VALUES (?, ?, ?, ?, ?, ?)
                            ON CONFLICT(\(column), host) DO UPDATE SET sent = sent + excluded.sent, received = received + excluded.received,
                                connections = connections + excluded.connections, denied = denied + excluded.denied
                            """, [.int(time), .integer(host), .integer(Int64(clamping: counts.sent)), .integer(Int64(clamping: counts.received)),
                                  .int(counts.connections), .int(counts.denied)])
                    }
                }
            }
        }
    }

    @discardableResult
    private func app(_ key: String, _ identity: ProcessIdentity?) throws -> Int64 {
        if let id = appIDs[key] {
            if let identity, appsByID[id] != identity {
                try database.run("UPDATE apps SET identity = ? WHERE id = ?", [.blob(try encoder.encode(identity)), .integer(id)])
                appsByID[id] = identity
            }
            return id
        }
        let identity = identity ?? ProcessIdentity.unknown
        try database.run("INSERT INTO apps(key, identity) VALUES (?, ?)", [.text(key), .blob(try encoder.encode(identity))])
        let id = database.lastInsertedRow
        appIDs[key] = id
        appsByID[id] = identity
        return id
    }

    private func host(_ key: HostKey, identity: ProcessIdentity?) throws -> Int64 {
        if let id = hostIDs[key] { return id }
        let app = try app(key.app, appIDs[key.app] == nil ? identity : nil)
        try database.run("INSERT INTO hosts(app, direction, name) VALUES (?, ?, ?)",
                         [.integer(app), .int(key.direction == .incoming ? 1 : 0), .text(key.name)])
        let id = database.lastInsertedRow
        hostIDs[key] = id
        hostsByID[id] = key
        return id
    }

    // MARK: Reading

    /// The hosts in a scope, as a list of ids SQL can read: nil for every host.
    private func hostFilter(_ scope: HistoryScope) -> String? {
        guard !scope.isEverything else { return nil }
        let ids = hostIDs.filter { scope.contains($0.key) }.map { String($0.value) }
        return "(" + (ids.isEmpty ? "-1" : ids.joined(separator: ",")) + ")"
    }

    /// The hosts only other people's programs reached, for Settings ▸ Security's "Hide other users' connections": SQL
    /// that leaves them out. Programs macOS runs for itself (as root or a system account) count as no one's.
    private func othersOnly(_ viewer: UInt32?) -> String {
        guard let viewer, viewer != 0 else { return "" }
        return " AND host NOT IN (SELECT host FROM users GROUP BY host HAVING max(user = \(viewer)) = 0 AND min(user) >= \(OtherUsers.firstPerson))"
    }

    /// Whether minutes still cover a time; older times are read from the hours.
    private func minutesCover(_ start: Date) -> Bool {
        start >= clock().addingTimeInterval(-Double(Self.minuteDays) * 86_400)
    }

    /// The hosts that had connections or traffic in a time, with what they did in it.
    /// With `hidingOthersFrom`, the hosts only other people's programs reached are left out.
    public func hosts(_ query: HistoryQuery, hidingOthersFrom viewer: UInt32? = nil) throws -> [HistoryHost] {
        let useMinutes = minutesCover(query.interval.start)
        let unit: Double = useMinutes ? 60 : 3_600
        let (table, column) = useMinutes ? ("minutes", "minute") : ("hours", "hour")
        let from = Int64((query.interval.start.timeIntervalSince1970 / unit).rounded(.down))
        let to = Int64((query.interval.end.timeIntervalSince1970 / unit).rounded(.up))
        var sql = """
            SELECT host, sum(sent), sum(received), sum(connections), sum(denied), min(\(column)), max(\(column)) FROM \(table)
            WHERE \(column) >= ? AND \(column) < ?
            """
        if let filter = hostFilter(query.scope) { sql += " AND host IN \(filter)" }
        sql += othersOnly(viewer) + " GROUP BY host"
        var found: [Int64: HistoryHost] = [:]
        try database.query(sql, [.integer(from), .integer(to)], cached: query.scope.isEverything && viewer == nil) { row in
            let id = row.integer(0)
            guard let key = hostsByID[id] else { return }
            let app = appIDs[key.app].flatMap { appsByID[$0] } ?? .unknown
            let counts = HistoryCounts(sent: UInt64(max(0, row.integer(1))), received: UInt64(max(0, row.integer(2))),
                                       connections: row.int(3), denied: row.int(4))
            found[id] = HistoryHost(key: key, app: app, addresses: [], ports: [], transports: [], viaNames: [], counts: counts, ruleIDs: [],
                                    firstSeen: Date(timeIntervalSince1970: Double(row.integer(5)) * unit),
                                    lastActivity: min(query.interval.end, Date(timeIntervalSince1970: Double(row.integer(6) + 1) * unit - 1)))
        }
        guard !found.isEmpty else { return [] }
        // Where each host was reached.
        try database.query("SELECT host, address, port, transport FROM addresses WHERE last >= ? ORDER BY last DESC",
                           [.integer(Int64(query.interval.start.timeIntervalSince1970))]) { row in
            let id = row.integer(0)
            guard var host = found[id], let address = row.text(1) else { return }
            if host.addresses.count < 8, !host.addresses.contains(address) { host.addresses.append(address) }
            let port = UInt16(clamping: row.int(2))
            if port > 0, !host.ports.contains(port) { host.ports.append(port) }
            if let transport = row.text(3).flatMap(TransportProtocol.init), !host.transports.contains(transport) { host.transports.append(transport) }
            found[id] = host
        }
        // The processes that connected for each app, and the rules that decided, from the connections kept.
        let range: [SQLiteValue] = [.real(query.interval.start.timeIntervalSince1970), .real(query.interval.end.timeIntervalSince1970)]
        try database.query("SELECT DISTINCT host, via FROM connections WHERE started >= ? AND started < ? AND via IS NOT NULL", range) { row in
            guard let via = row.text(1), var host = found[row.integer(0)], !host.viaNames.contains(via) else { return }
            host.viaNames.append(via)
            found[row.integer(0)] = host
        }
        try database.query("SELECT DISTINCT host, rule FROM connections WHERE started >= ? AND started < ? AND rule IS NOT NULL", range) { row in
            guard let rule = row.text(1).flatMap(UUID.init(uuidString:)), var host = found[row.integer(0)], !host.ruleIDs.contains(rule) else { return }
            host.ruleIDs.append(rule)
            found[row.integer(0)] = host
        }
        return found.values.map { host in
            var host = host
            host.ports.sort()
            host.viaNames.sort()
            host.transports.sort { $0.rawValue < $1.rawValue }
            return host
        }
    }

    /// Traffic in steps across a time. Steps under a minute aren't kept here (`HistoryRecorder` has the last 15 minutes
    /// by second); steps under an hour come from the minutes while they're kept, and from the hours after.
    public func chart(_ query: ChartQuery) throws -> [ChartBucket] {
        var buckets = query.starts.map { ChartBucket(start: $0, counts: HistoryCounts()) }
        guard !buckets.isEmpty, query.step >= 60 else { return buckets }
        let useMinutes = query.step < 3_600 && minutesCover(query.interval.start)
        let unit: Double = useMinutes ? 60 : 3_600
        let (table, column) = useMinutes ? ("minutes", "minute") : ("hours", "hour")
        let start = query.interval.start.timeIntervalSince1970
        let from = Int64((start / unit).rounded(.down))
        let to = Int64((query.interval.end.timeIntervalSince1970 / unit).rounded(.up))
        var sql = "SELECT \(column), sum(sent), sum(received), sum(connections), sum(denied) FROM \(table) WHERE \(column) >= ? AND \(column) < ?"
        if let filter = hostFilter(query.scope) { sql += " AND host IN \(filter)" }
        sql += " GROUP BY \(column)"
        try database.query(sql, [.integer(from), .integer(to)], cached: query.scope.isEverything) { row in
            let offset = Double(row.integer(0)) * unit - start
            let index = max(0, min(buckets.count - 1, Int((offset / query.step).rounded(.down))))
            buckets[index].counts += HistoryCounts(sent: UInt64(max(0, row.integer(1))), received: UInt64(max(0, row.integer(2))),
                                                   connections: row.int(3), denied: row.int(4))
        }
        return buckets
    }

    /// The connections that started in a time, newest first. With `hidingOthersFrom`, those to hosts only other
    /// people's programs reached are left out.
    public func log(_ query: LogQuery, hidingOthersFrom viewer: UInt32? = nil) throws -> [LoggedConnection] {
        var sql = """
            SELECT flow, host, via, started, ended, address, port, transport, sent, received, action, reason, rule FROM connections
            WHERE started >= ? AND started < ?
            """
        if let filter = hostFilter(query.scope) { sql += " AND host IN \(filter)" }
        sql += othersOnly(viewer) + " ORDER BY started DESC LIMIT ?"
        var found: [LoggedConnection] = []
        try database.query(sql, [.real(query.interval.start.timeIntervalSince1970), .real(query.interval.end.timeIntervalSince1970),
                                 .int(query.limit)], cached: query.scope.isEverything && viewer == nil) { row in
            guard let id = row.text(0).flatMap(UUID.init(uuidString:)), let key = hostsByID[row.integer(1)] else { return }
            let app = appIDs[key.app].flatMap { appsByID[$0] } ?? .unknown
            let remote = row.text(5).map { NetworkEndpoint(address: $0, port: UInt16(clamping: row.int(6))) }
            let verdict = FlowVerdict(row.text(10).flatMap(FlowVerdict.Action.init) ?? .allowed, row.text(11).flatMap(FlowVerdict.Reason.init) ?? .rule,
                                      rule: row.text(12).flatMap(UUID.init(uuidString:)))
            found.append(LoggedConnection(id: id, started: Date(timeIntervalSince1970: row.real(3)),
                                          ended: row.isNull(4) ? nil : Date(timeIntervalSince1970: row.real(4)), app: app, viaName: row.text(2),
                                          key: key, remote: remote, transport: row.text(7).flatMap(TransportProtocol.init) ?? .other,
                                          sent: UInt64(max(0, row.integer(8))), received: UInt64(max(0, row.integer(9))), verdict: verdict))
        }
        return found
    }

    // MARK: At a glance

    /// What GuardDog's widgets show of the history at `now` (`ActivitySummary`): the last day added up from the minutes,
    /// how many of its connections a blocklist denied, the latest denied ones (newest first), and the last hour minute
    /// by minute, the last step being the minute going on now. With `hidingOthersFrom`, the hosts only other people's
    /// programs reached are left out.
    public func glance(at now: Date, recentLimit: Int = ActivitySummary.recentLimit, hidingOthersFrom viewer: UInt32? = nil) throws -> HistoryGlance {
        let thisMinute = Int64((now.timeIntervalSince1970 / 60).rounded(.down))
        let firstMinute = thisMinute - Int64(ActivitySummary.window / 60) + 1
        let hourStart = thisMinute - Int64(ActivitySummary.hourSteps) + 1
        var day = HistoryCounts()
        var hour = (0..<ActivitySummary.hourSteps).map {
            ChartBucket(start: Date(timeIntervalSince1970: Double(hourStart + Int64($0)) * 60), counts: HistoryCounts())
        }
        let others = othersOnly(viewer)
        try database.query("""
            SELECT minute, sum(sent), sum(received), sum(connections), sum(denied) FROM minutes WHERE minute >= ? AND minute <= ?\(others)
            GROUP BY minute
            """, [.integer(firstMinute), .integer(thisMinute)], cached: viewer == nil) { row in
            let counts = HistoryCounts(sent: UInt64(max(0, row.integer(1))), received: UInt64(max(0, row.integer(2))),
                                       connections: row.int(3), denied: row.int(4))
            day += counts
            let step = Int(row.integer(0) - hourStart)
            if hour.indices.contains(step) { hour[step].counts += counts }
        }
        // Connections are kept to the second; the day starts with its first minute.
        let range: [SQLiteValue] = [.real(Double(firstMinute) * 60), .real(Double(thisMinute + 1) * 60)]
        var blocked = 0
        try database.query("""
            SELECT count(*) FROM connections WHERE started >= ? AND started < ? AND action = 'denied' AND reason = 'blocklist'\(others)
            """, range, cached: viewer == nil) { row in blocked = row.int(0) }
        var latest: [ActivitySummary.Denial] = []
        try database.query("""
            SELECT flow, host, started, reason FROM connections WHERE started >= ? AND started < ? AND action = 'denied'\(others)
            ORDER BY started DESC LIMIT ?
            """, range + [.int(max(0, recentLimit))], cached: viewer == nil) { row in
            guard let id = row.text(0).flatMap(UUID.init(uuidString:)), let key = hostsByID[row.integer(1)] else { return }
            let app = appIDs[key.app].flatMap { appsByID[$0] } ?? .unknown
            latest.append(ActivitySummary.Denial(id: id, app: app, key: key, at: Date(timeIntervalSince1970: row.real(2)),
                                                 byBlocklist: row.text(3) == FlowVerdict.Reason.blocklist.rawValue))
        }
        return HistoryGlance(madeAt: now, day: day, blockedByBlocklists: blocked, recentDenials: latest, lastHour: hour)
    }

    // MARK: Forgetting

    /// Deletes everything about some hosts (or everything at all), for "Remove from List".
    public func forget(_ scope: HistoryScope) throws {
        try database.transaction {
            if scope.isEverything {
                try database.execute("DELETE FROM connections; DELETE FROM minutes; DELETE FROM hours; DELETE FROM addresses; DELETE FROM users; DELETE FROM hosts;")
                hostIDs = [:]
                hostsByID = [:]
                return
            }
            guard let filter = hostFilter(scope) else { return }
            for table in ["connections", "minutes", "hours", "addresses", "users"] {
                try database.query("DELETE FROM \(table) WHERE host IN \(filter)", cached: false) { _ in }
            }
            try database.query("DELETE FROM hosts WHERE id IN \(filter)", cached: false) { _ in }
            for (key, id) in hostIDs where scope.contains(key) {
                hostIDs.removeValue(forKey: key)
                hostsByID.removeValue(forKey: id)
            }
        }
    }

    /// Deletes what's older than it's kept for. Run once a day or so.
    public func prune(retention: HistoryRetention) throws {
        let now = clock().timeIntervalSince1970
        let day = 86_400.0
        let connectionDays = Double(min(Self.connectionDays, retention.days))
        let minuteDays = Double(min(Self.minuteDays, retention.days))
        try database.transaction {
            try database.run("DELETE FROM connections WHERE started < ?", [.real(now - connectionDays * day)])
            try database.run("DELETE FROM minutes WHERE minute < ?", [.integer(Int64((now - minuteDays * day) / 60))])
            try database.run("DELETE FROM hours WHERE hour < ?", [.integer(Int64((now - Double(retention.days) * day) / 3_600))])
            try database.run("DELETE FROM addresses WHERE last < ?", [.integer(Int64(now - Double(retention.days) * day))])
        }
    }

    /// How many connections are kept: for tests and the filter's log.
    public func connectionCount() throws -> Int {
        try database.integer("SELECT count(*) FROM connections")
    }
}
