import Foundation

/// A subscription that's due to be downloaded: a blocklist, or a remote rule group (`format` nil).
public struct SubscriptionTarget: Sendable, Hashable {
    public var id: UUID
    public var name: String
    public var url: URL
    /// A blocklist's form; nil for a rule group.
    public var format: BlocklistFormat?

    public init(id: UUID, name: String, url: URL, format: BlocklistFormat?) {
        self.id = id
        self.name = name
        self.url = url
        self.format = format
    }
}

/// A subscription's download, read.
public enum SubscriptionContent: Sendable {
    case blocklist(BlocklistContent)
    case group(RuleFile)

    /// Reads a download for its subscription. Throws when nothing in it can be read.
    public static func read(_ data: Data, for target: SubscriptionTarget) throws -> SubscriptionContent {
        if let format = target.format { return .blocklist(try BlocklistParser.parse(data, format: format)) }
        return .group(try RuleFile.read(data))
    }
}

// Profiles, groups, blocklists, networks, ended rules, several changes at once, and backups.
extension FilterCore {
    // MARK: Profiles

    /// Adds a profile, or changes one.
    public func saveProfile(_ profile: Profile) throws {
        try lock.withLock {
            let name = profile.name.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { throw FilterCoreError.invalid("A profile needs a name.") }
            var profile = profile
            profile.name = name
            let mode = effectiveMode
            if let index = library.profiles.firstIndex(where: { $0.id == profile.id }) {
                profile.created = library.profiles[index].created
                library.profiles[index] = profile
            } else {
                library.profiles.append(profile)
            }
            libraryDidChange()
            // The profile that's on may have a new mode.
            decideWaiting(ifModeWas: mode, at: clock())
        }
    }

    /// Deletes a profile and the rules in it. Networks that turned it on do nothing now.
    public func deleteProfile(_ id: UUID) {
        lock.withLock {
            guard library.profiles.contains(where: { $0.id == id }) else { return }
            let now = clock()
            let mode = effectiveMode
            library.profiles.removeAll { $0.id == id }
            for index in library.networks.indices where library.networks[index].action == .activate(id) {
                library.networks[index].action = .nothing
            }
            if settings.unknownNetwork == .activate(id) {
                settings.unknownNetwork = .nothing
                settingsDidChange()
            }
            if settings.activeProfileID == id {
                settings.activeProfileID = nil
                settingsDidChange()
            }
            rules.removeAll { $0.profileID == id }
            libraryDidChange()
            rulesDidChange()
            decideWaiting(ifModeWas: mode, at: now)
            reconsiderAlerts(at: now)
        }
    }

    /// Turns a profile on (nil: every profile off).
    public func activateProfile(_ id: UUID?) throws {
        try lock.withLock {
            if let id, library.profile(id) == nil { throw FilterCoreError.invalid("That profile isn’t there any more.") }
            activateLocked(id)
        }
    }

    /// Turns a profile on: its rules apply, and its mode if it has one.
    func activateLocked(_ id: UUID?) {
        guard settings.activeProfileID != id else { return }
        let now = clock()
        let mode = effectiveMode
        settings.activeProfileID = id
        settingsDidChange()
        rulesDidChange()
        decideWaiting(ifModeWas: mode, at: now)
        reconsiderAlerts(at: now)
    }

    // MARK: Groups

    /// Adds a group (local, or remote: subscribed to at an address), or changes one: its name, notes, whether it's on,
    /// a remote group's address, interval, whether it ignores allow rules, and which of its rules are off. How its
    /// downloads went is the filter's to keep.
    public func saveGroup(_ group: RuleGroup) throws {
        try lock.withLock {
            try saveGroupLocked(group)
            rulesDidChange()
            reconsiderAlerts(at: clock())
        }
    }

    func saveGroupLocked(_ group: RuleGroup) throws {
        let name = group.name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { throw FilterCoreError.invalid("A group needs a name.") }
        var group = group
        group.name = name
        if let index = library.groups.firstIndex(where: { $0.id == group.id }) {
            let old = library.groups[index]
            group.kind = old.kind
            group.created = old.created
            group.entryCount = old.entryCount
            group.summary = old.summary
            if old.kind == .remote {
                guard var subscription = group.subscription, Subscription.isValid(subscription.url) else {
                    throw FilterCoreError.invalid("A subscribed group needs an https address.")
                }
                let oldSubscription = old.subscription
                if subscription.url == oldSubscription?.url {
                    subscription.lastChecked = oldSubscription?.lastChecked
                    subscription.lastUpdated = oldSubscription?.lastUpdated
                    subscription.lastError = oldSubscription?.lastError
                } else {
                    subscription.lastChecked = nil
                    subscription.lastUpdated = nil
                    subscription.lastError = nil
                }
                group.subscription = subscription
            } else {
                group.subscription = nil
                group.disabledRules = []
            }
            library.groups[index] = group
            if old.isEnabled != group.isEnabled { listGeneration += 1 }
            if group.kind == .remote {
                for ruleIndex in rules.indices where rules[ruleIndex].groupID == group.id {
                    rules[ruleIndex].isEnabled = !group.disabledRules.contains(rules[ruleIndex].id)
                }
            }
        } else {
            switch group.kind {
            case .factory:
                throw FilterCoreError.invalid("Only GuardDog adds its own groups.")
            case .remote:
                guard var subscription = group.subscription, Subscription.isValid(subscription.url) else {
                    throw FilterCoreError.invalid("A subscribed group needs an https address.")
                }
                subscription.lastChecked = nil
                subscription.lastUpdated = nil
                subscription.lastError = nil
                group.subscription = subscription
                group.entryCount = 0
            case .local:
                group.subscription = nil
            }
            library.groups.append(group)
        }
        libraryDidChange()
    }

    /// Deletes a group and its rules. GuardDog's own groups can only be turned off.
    public func deleteGroup(_ id: UUID) throws {
        try lock.withLock {
            guard let group = library.group(id) else { return }
            guard group.kind != .factory else { throw FilterCoreError.invalid("GuardDog’s own groups can be turned off, not deleted.") }
            library.groups.removeAll { $0.id == id }
            rules.removeAll { $0.groupID == id }
            if listContents.removeValue(forKey: id) != nil { listGeneration += 1 }
            forgetListUse(id)
            libraryDidChange()
            rulesDidChange()
            reconsiderAlerts(at: clock())
        }
    }

    // MARK: Blocklists

    /// Adds a blocklist, or changes one: its name, form, address, interval and whether it's on. A list kept on this Mac
    /// (no subscription) keeps its entries, read again from its file when its form changed.
    public func saveBlocklist(_ list: Blocklist) throws {
        try lock.withLock {
            guard var subscription = list.subscription else { return try saveLocalList(list, file: nil) }
            let name = list.name.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { throw FilterCoreError.invalid("A blocklist needs a name.") }
            guard Subscription.isValid(subscription.url) else { throw FilterCoreError.invalid("A blocklist needs an https address.") }
            var list = list
            list.name = name
            list.imported = nil
            if let index = library.blocklists.firstIndex(where: { $0.id == list.id }) {
                let old = library.blocklists[index]
                guard let oldSubscription = old.subscription else {
                    throw FilterCoreError.invalid("A blocklist kept on this Mac can’t be downloaded from an address: add the address as a list of its own.")
                }
                list.created = old.created
                list.entryCount = old.entryCount
                if subscription.url == oldSubscription.url, list.format == old.format {
                    subscription.lastChecked = oldSubscription.lastChecked
                    subscription.lastUpdated = oldSubscription.lastUpdated
                    subscription.lastError = oldSubscription.lastError
                } else {
                    subscription.lastChecked = nil
                    subscription.lastUpdated = nil
                    subscription.lastError = nil
                }
                list.subscription = subscription
                library.blocklists[index] = list
                if old.isEnabled != list.isEnabled { listGeneration += 1 }
            } else {
                try checkRoomForAList()
                subscription.lastChecked = nil
                subscription.lastUpdated = nil
                subscription.lastError = nil
                list.subscription = subscription
                list.entryCount = 0
                library.blocklists.append(list)
            }
            libraryDidChange()
        }
    }

    /// Adds a blocklist kept on this Mac, its entries read from a file's content, or puts a file's entries in place of
    /// such a list's: its name, form and whether it's on change with it. Throws when nothing in the file can be read.
    public func saveBlocklistFile(_ list: Blocklist, file: Data) throws {
        try lock.withLock { try saveLocalList(list, file: file) }
    }

    /// (Locked.) A list kept on this Mac, added or changed. `file` nil keeps its entries (read again when its form
    /// changed).
    private func saveLocalList(_ list: Blocklist, file: Data?) throws {
        let name = list.name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { throw FilterCoreError.invalid("A blocklist needs a name.") }
        let old = library.blocklist(list.id)
        if let old, !old.isLocal {
            throw FilterCoreError.invalid("A blocklist downloaded from an address can’t take a file’s entries: add the file as a list of its own.")
        }
        if old == nil { try checkRoomForAList() }
        guard let data = file ?? listFiles[list.id] else { throw FilterCoreError.invalid("A blocklist kept on this Mac needs a file of entries.") }
        guard data.count <= Blocklist.sizeLimit else { throw FilterCoreError.invalid("The file is larger than GuardDog reads (64 MB).") }
        let content: BlocklistContent
        if file == nil, let old, old.format == list.format, let kept = listContents[list.id] {
            content = kept
        } else {
            do {
                content = try BlocklistParser.parse(data, format: list.format)
            } catch {
                throw FilterCoreError.invalid(error.localizedDescription)
            }
        }
        var list = list
        list.name = name
        list.subscription = nil
        list.catalogID = nil
        list.created = old?.created ?? list.created
        list.entryCount = content.count
        list.imported = file == nil ? old?.imported ?? clock() : clock()
        if let index = library.blocklists.firstIndex(where: { $0.id == list.id }) {
            library.blocklists[index] = list
        } else {
            library.blocklists.append(list)
        }
        if file != nil || old?.format != list.format || old?.isEnabled != list.isEnabled { listGeneration += 1 }
        listContents[list.id] = content
        if file != nil {
            listFiles[list.id] = data
            listFilesChanged.insert(list.id)
        }
        libraryDidChange()
    }

    /// (Locked.) Throws when another blocklist wouldn't fit with the lists and subscribed groups there are.
    private func checkRoomForAList() throws {
        guard library.blocklists.count + library.groups.count(where: \.isRemote) < BlocklistIndex.maximumSources else {
            throw FilterCoreError.invalid("GuardDog keeps up to \(BlocklistIndex.maximumSources) blocklists and subscribed groups.")
        }
    }

    /// A list kept on this Mac, its file read again when the filter starts: nothing about it changes but what it lists.
    /// Throws when the file can't be read.
    public func blocklistFileLoaded(_ id: UUID, file: Data) throws {
        try lock.withLock {
            guard let list = library.blocklist(id), list.isLocal else { return }
            listContents[id] = try BlocklistParser.parse(file, format: list.format)
            listFiles[id] = file
            listGeneration += 1
        }
    }

    /// What a blocklist lists, for exporting it: its entries and, for a list kept on this Mac, its file. nil for a list
    /// there isn't, or one not downloaded yet.
    public func blocklistFile(_ id: UUID) -> BlocklistFile? {
        lock.withLock {
            guard library.blocklist(id) != nil, let content = listContents[id] else { return nil }
            return BlocklistFile(content: content, file: listFiles[id])
        }
    }

    public func deleteBlocklist(_ id: UUID) {
        lock.withLock {
            guard library.blocklists.contains(where: { $0.id == id }) else { return }
            library.blocklists.removeAll { $0.id == id }
            if listContents.removeValue(forKey: id) != nil { listGeneration += 1 }
            listFiles.removeValue(forKey: id)
            listFilesChanged.remove(id)
            forgetListUse(id)
            libraryDidChange()
        }
    }

    /// Turns blocklist entries off (or on again), in every list that has them.
    public func setEntries(_ entries: [String], enabled: Bool) {
        lock.withLock {
            let before = library.disabledEntries
            if enabled { library.disabledEntries.subtract(entries) } else { library.disabledEntries.formUnion(entries) }
            guard library.disabledEntries != before else { return }
            libraryDidChange()
            reconsiderAlerts(at: clock())
        }
    }

    /// The entries of the blocklists that are on (or of one list), a page at a time. Narrowed down before anything is
    /// made of them, and only the page's are made in full: there can be millions.
    public func blocklistEntries(_ query: BlocklistEntryQuery) -> BlocklistEntryPage {
        let (index, disabled, use, contents) = lock.withLock { (blocklist, library.disabledEntries, entryUse, query.source.flatMap { listContents[$0] }) }
        let term = Array(query.search.trimmingCharacters(in: .whitespaces).lowercased().utf8)
        let keep = { (text: String) -> Bool in
            (term.isEmpty || text.containsBytes(term)) && (!query.onlyDisabled || disabled.contains(text)) && (!query.onlyUsed || use[text] != nil)
        }
        let offset = max(0, query.offset), limit = max(0, min(query.limit, 5_000))
        var entries: [BlocklistEntry] = []
        var total = 0
        if let source = query.source {
            guard let contents else { return BlocklistEntryPage(entries: [], total: 0) }
            // A list's entries are in order already: its names, its domains, its addresses, each sorted.
            for (kind, texts) in [(BlocklistEntry.Kind.host, contents.hosts), (.domain, contents.domains), (.address, contents.addresses)] {
                for text in texts where keep(text) {
                    if total >= offset, entries.count < limit { entries.append(BlocklistEntry(text: text, kind: kind, sources: [source])) }
                    total += 1
                }
            }
        } else {
            (entries, total) = index.entries(where: keep, offset: offset, limit: limit)
        }
        let page = entries.map { entry -> BlocklistEntry in
            var entry = entry
            entry.isEnabled = !disabled.contains(entry.text)
            entry.useCount = use[entry.text]?.count ?? 0
            entry.lastUsed = use[entry.text]?.last
            return entry
        }
        return BlocklistEntryPage(entries: Array(page), total: total)
    }

    /// What the blocklists denied: by each list there is, and in all (the entries' use, which counts each connection once).
    public func blocklistTotals() -> BlocklistTotals {
        lock.withLock {
            let known = Set(library.blocklists.map(\.id) + library.groups.filter(\.isRemote).map(\.id))
            var denied = 0
            var last: Date?
            for use in entryUse.values {
                denied += use.count
                last = max(last ?? use.last, use.last)
            }
            return BlocklistTotals(lists: listUseRecords.filter { known.contains($0.list) }, denied: denied, lastDenied: last)
        }
    }

    private func forgetListUse(_ id: UUID) {
        if listUse.removeValue(forKey: id) != nil { listUseChanged = true }
    }

    /// The entry of the lists that are on that would deny a connection to this host or address, as when deciding one.
    public func blocklistMatch(host: String?, address: String?) -> BlocklistMatch? {
        let (index, disabled) = lock.withLock { (blocklist, library.disabledEntries) }
        return index.match(host: host.map(HostName.normalized).flatMap { $0.isEmpty ? nil : $0 }, address: address.flatMap(IPAddress.init),
                           disabled: disabled)
    }

    /// Which of the blocklists that are on list each of these (`BlocklistIndex.sources(naming:)`). At most 500 at once.
    public func lists(naming names: [String]) -> [String: [UUID]] {
        let (index, disabled) = lock.withLock { (blocklist, library.disabledEntries) }
        var found: [String: [UUID]] = [:]
        for name in names.prefix(500) {
            let sources = index.sources(naming: name, disabled: disabled)
            if !sources.isEmpty { found[name] = sources }
        }
        return found
    }

    /// Whether the entries filed differ from what the lists hold now, so `rebuildBlocklistIndex` should run.
    public var needsBlocklistIndex: Bool { lock.withLock { indexedGeneration != listGeneration } }

    /// Files the entries of the blocklists and remote groups that are on again: the filing is done without holding the
    /// decisions up, and used if nothing changed meanwhile.
    public func rebuildBlocklistIndex() {
        let (sources, generation) = lock.withLock { () -> ([BlocklistIndex.Source], Int) in
            let lists = library.blocklists.filter(\.isEnabled).map(\.id)
            let groups = library.groups.filter { $0.isRemote && $0.isEnabled }.map(\.id)
            return ((lists + groups).compactMap { id in listContents[id].map { BlocklistIndex.Source(id: id, content: $0) } }, listGeneration)
        }
        let index = BlocklistIndex(sources)
        lock.withLock {
            guard generation == listGeneration else { return }
            blocklist = index
            indexedGeneration = generation
            self.generation += 1
            if seedsListUse {
                // Each entry's denials count for the lists that name it now.
                seedsListUse = false
                for (entry, use) in entryUse {
                    noteListUse(Set(index.sources(naming: entry, disabled: library.disabledEntries)), count: use.count, at: use.last)
                }
                listUseChanged = true
            }
            reconsiderAlerts(at: clock())
        }
    }

    // MARK: Subscriptions

    /// The subscriptions to download now: those whose interval has passed, those never downloaded, and those asked for
    /// (`requestUpdate`).
    public func dueSubscriptions() -> [SubscriptionTarget] {
        lock.withLock {
            let now = clock()
            defer { forcedUpdates = [] }
            var due: [SubscriptionTarget] = []
            for list in library.blocklists where list.isEnabled {
                guard let subscription = list.subscription, forcedUpdates.contains(list.id) || subscription.isDue(at: now) else { continue }
                due.append(SubscriptionTarget(id: list.id, name: list.name, url: subscription.url, format: list.format))
            }
            for group in library.groups where group.isRemote && group.isEnabled {
                guard let subscription = group.subscription, forcedUpdates.contains(group.id) || subscription.isDue(at: now) else { continue }
                due.append(SubscriptionTarget(id: group.id, name: group.name, url: subscription.url, format: nil))
            }
            return due
        }
    }

    /// Update Now: these subscriptions (or, empty, every one) are downloaded at once.
    public func requestUpdate(_ ids: [UUID]) {
        lock.withLock {
            let all = library.blocklists.filter { !$0.isLocal }.map(\.id) + library.groups.filter(\.isRemote).map(\.id)
            forcedUpdates.formUnion(ids.isEmpty ? all : ids.filter(all.contains))
        }
    }

    /// A subscription's download was read: its entries (and a group's rules) take the place of the last ones.
    public func subscriptionUpdated(_ id: UUID, content: SubscriptionContent, at now: Date) {
        lock.withLock {
            install(id, content: content, marksNew: settings.advanced.marksSubscribedRulesForReview)
            var entries = 0, ruleCount = 0, name = ""
            if let index = library.blocklists.firstIndex(where: { $0.id == id && !$0.isLocal }) {
                library.blocklists[index].subscription?.lastChecked = now
                library.blocklists[index].subscription?.lastUpdated = now
                library.blocklists[index].subscription?.lastError = nil
                entries = listContents[id]?.count ?? 0
                library.blocklists[index].entryCount = entries
                name = library.blocklists[index].name
            } else if let index = library.groups.firstIndex(where: { $0.id == id }) {
                library.groups[index].subscription?.lastChecked = now
                library.groups[index].subscription?.lastUpdated = now
                library.groups[index].subscription?.lastError = nil
                entries = listContents[id]?.count ?? 0
                library.groups[index].entryCount = entries
                ruleCount = rules.count { $0.groupID == id }
                name = library.groups[index].name
            } else {
                return
            }
            libraryDidChange()
            events.append(.notice(.subscriptionUpdated(name: name, entries: entries, rules: ruleCount)))
        }
    }

    /// A subscription's download kept from before, read when the filter starts: nothing about it changes but what it
    /// lists.
    public func subscriptionLoaded(_ id: UUID, content: SubscriptionContent) {
        lock.withLock {
            guard library.blocklist(id).map({ !$0.isLocal }) == true || library.group(id)?.isRemote == true else { return }
            install(id, content: content)
        }
    }

    /// `marksNew`: rules the group didn't have before are listed under To Review (not on the first download, when
    /// every rule is new).
    private func install(_ id: UUID, content: SubscriptionContent, marksNew: Bool = false) {
        switch content {
        case let .blocklist(entries):
            listContents[id] = entries
        case let .group(file):
            guard var group = library.group(id), group.isRemote,
                  let index = library.groups.firstIndex(where: { $0.id == id }) else { return }
            listContents[id] = file.blocklistContent
            if !file.description.isEmpty { group.summary = file.description }
            let before = Set(rules.filter { $0.groupID == id }.map(\.id))
            var fresh = RuleFile.subscribedRules(file, group: group)
            let ids = Set(fresh.map(\.id))
            // Rules turned off, or waiting to be looked at, that the group no longer has are forgotten.
            group.disabledRules.formIntersection(ids)
            var toReview = (group.rulesToReview ?? []).intersection(ids)
            if marksNew, !before.isEmpty {
                let added = ids.subtracting(before)
                toReview.formUnion(added)
                for ruleIndex in fresh.indices where added.contains(fresh[ruleIndex].id) { fresh[ruleIndex].needsReview = true }
            }
            group.rulesToReview = toReview.isEmpty ? nil : toReview
            library.groups[index] = group
            rules.removeAll { $0.groupID == id }
            rules.append(contentsOf: fresh)
            rulesDidChange()
        }
        listGeneration += 1
    }

    /// A subscription couldn't be downloaded or read: what it listed stays, and it's tried again later.
    public func subscriptionFailed(_ id: UUID, reason: String, at now: Date) {
        lock.withLock {
            var name = ""
            if let index = library.blocklists.firstIndex(where: { $0.id == id && !$0.isLocal }) {
                library.blocklists[index].subscription?.lastChecked = now
                library.blocklists[index].subscription?.lastError = reason
                name = library.blocklists[index].name
            } else if let index = library.groups.firstIndex(where: { $0.id == id }) {
                library.groups[index].subscription?.lastChecked = now
                library.groups[index].subscription?.lastError = reason
                name = library.groups[index].name
            } else {
                return
            }
            libraryDidChange()
            events.append(.notice(.subscriptionFailed(name: name, reason: reason)))
        }
    }

    // MARK: Networks

    /// The network the Mac is on now (nil: none GuardDog can tell). Joining one does what it's set to; joining one
    /// GuardDog hasn't seen does what Settings says for unknown networks.
    public func noteNetwork(_ sighting: NetworkSighting?) {
        lock.withLock {
            let now = clock()
            guard let sighting, let id = KnownNetwork.normalizedMAC(sighting.routerMAC) else {
                if library.currentNetworkID != nil {
                    library.currentNetworkID = nil
                    libraryDidChange()
                }
                return
            }
            guard library.currentNetworkID != id else { return }
            library.currentNetworkID = id
            if let index = library.networks.firstIndex(where: { $0.id == id }) {
                library.networks[index].lastSeen = now
                libraryDidChange()
                apply(library.networks[index].action, network: library.networks[index].name)
                return
            }
            var network = KnownNetwork(id: id, name: "Network " + id.suffix(5).uppercased(), firstSeen: now)
            switch settings.unknownNetwork {
            case .nothing:
                library.networks.append(network)
                libraryDidChange()
            case .ask:
                library.networks.append(network)
                libraryDidChange()
                events.append(.notice(.newNetwork(network)))
            case let .activate(profile):
                network.action = .activate(profile)
                library.networks.append(network)
                libraryDidChange()
                apply(network.action, network: network.name)
            }
        }
    }

    /// Does what joining a network is set to do.
    private func apply(_ action: NetworkAction, network: String) {
        guard case let .activate(profile) = action, settings.activeProfileID != profile else { return }
        if let profile, library.profile(profile) == nil { return }
        activateLocked(profile)
        events.append(.notice(.profileSwitched(profile: library.profile(profile)?.name, network: network)))
    }

    /// Renames a network, or changes what joining it does (which happens at once when the Mac is on it).
    public func saveNetwork(_ network: KnownNetwork) throws {
        try lock.withLock {
            guard let index = library.networks.firstIndex(where: { $0.id == network.id }) else {
                throw FilterCoreError.invalid("GuardDog doesn’t know that network any more.")
            }
            let name = network.name.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { throw FilterCoreError.invalid("A network needs a name.") }
            if case let .activate(profile?) = network.action, library.profile(profile) == nil {
                throw FilterCoreError.invalid("That profile isn’t there any more.")
            }
            let old = library.networks[index]
            library.networks[index].name = name
            library.networks[index].action = network.action
            libraryDidChange()
            if library.currentNetworkID == network.id, old.action != network.action { apply(network.action, network: name) }
        }
    }

    public func forgetNetworks(_ ids: [String]) {
        lock.withLock {
            let gone = Set(ids)
            library.networks.removeAll { gone.contains($0.id) }
            if let current = library.currentNetworkID, gone.contains(current) { library.currentNetworkID = nil }
            libraryDidChange()
        }
    }

    /// The Wi-Fi network's name, as GuardDog Helper reads it: kept with the network the Mac is on, which takes it as its
    /// name until it's given another.
    public func noteWiFiName(_ name: String?) {
        lock.withLock {
            guard let name, !name.isEmpty, let id = library.currentNetworkID,
                  let index = library.networks.firstIndex(where: { $0.id == id }), library.networks[index].wifiName != name else { return }
            let old = library.networks[index]
            library.networks[index].wifiName = name
            if old.name == "Network " + id.suffix(5).uppercased() || old.name == old.wifiName { library.networks[index].name = name }
            libraryDidChange()
        }
    }

    // MARK: Ended rules

    /// Brings ended rules back, lasting forever now.
    public func restoreEnded(_ ids: [UUID]) throws {
        try lock.withLock {
            let wanted = Set(ids)
            let back = ended.filter { wanted.contains($0.id) }.map { ended -> Rule in
                var rule = ended.rule
                rule.lifetime = .forever
                rule.modified = clock()
                if indexByID[rule.id] != nil { rule.id = UUID() }
                if library.profile(rule.profileID) == nil { rule.profileID = nil }
                if library.group(rule.groupID) == nil { rule.groupID = nil }
                return rule
            }
            for rule in back { try Self.check(rule) }
            ended.removeAll { wanted.contains($0.id) }
            endedChanged = true
            insert(back)
            reconsiderAlerts(at: clock())
        }
    }

    public func forgetEnded(_ ids: [UUID]) {
        lock.withLock {
            let gone = Set(ids)
            ended.removeAll { gone.contains($0.id) }
            endedChanged = true
        }
    }

    // MARK: Several changes at once

    /// Makes several changes at once, or none: groups are added or changed first, then rules added, changed and deleted.
    public func change(_ changes: RuleChanges) throws {
        try lock.withLock {
            let savedLibrary = library
            do {
                for group in changes.groups {
                    guard group.kind == .local || library.group(group.id) != nil else {
                        throw FilterCoreError.invalid("Only local groups are added with rules.")
                    }
                    try saveGroupLocked(group)
                }
                for rule in changes.add + changes.update { try check(rule) }
                let gone = Set(changes.delete)
                guard !rules.contains(where: { gone.contains($0.id) && isSubscribed($0) }) else { throw FilterCoreError.subscribedRule }
            } catch {
                if library != savedLibrary {
                    library = savedLibrary
                    libraryDidChange()
                }
                throw error
            }
            let now = clock()
            update(changes.update, at: now)
            let gone = Set(changes.delete)
            rules.removeAll { gone.contains($0.id) }
            rulesDidChange()
            insert(changes.add.map(prepared))
            reconsiderAlerts(at: now)
        }
    }

    // MARK: Backups

    /// Everything to back up: this Mac's rules, the library and the settings.
    public func backup(appVersion: String) -> FilterBackup {
        lock.withLock {
            let files = library.blocklists.filter(\.isLocal).compactMap { list in listFiles[list.id].map { (list.id.uuidString, $0) } }
            return FilterBackup(created: clock(), appVersion: appVersion, rules: rules.filter { !isSubscribed($0) }, library: library, settings: settings,
                                listFiles: files.isEmpty ? nil : Dictionary(files, uniquingKeysWith: { first, _ in first }))
        }
    }

    /// Puts a backup in place of the rules, the library and the settings. Subscriptions are downloaded again.
    public func restore(_ backup: FilterBackup) {
        lock.withLock {
            let backup = backup.prepared()
            let now = clock()
            let mode = effectiveMode
            var restored = backup.library
            let hadFactoryGroups = restored.groups.contains { $0.kind == .factory }
            let addedGroups = restored.addFactoryGroups(now: now)
            restored.currentNetworkID = library.currentNetworkID
            library = restored
            var newSettings = backup.settings
            if library.profile(newSettings.activeProfileID) == nil { newSettings.activeProfileID = nil }
            newSettings.hasChosenMode = true
            settings = newSettings
            let joiningGroups = FactoryGroups.rulesJoining(backup.rules, added: addedGroups, hadFactoryGroups: hadFactoryGroups, now: now)
            rules = backup.rules + joiningGroups + FactoryRules.rulesJoining(backup.rules + joiningGroups, now: now)
            listContents = listContents.filter { id, _ in library.blocklist(id).map { !$0.isLocal } ?? false }
            // The lists kept on this Mac come with their files; one whose file is missing or unreadable lists nothing.
            listFiles = [:]
            for index in library.blocklists.indices where library.blocklists[index].isLocal {
                let list = library.blocklists[index]
                guard let file = backup.listFiles?[list.id.uuidString], let content = try? BlocklistParser.parse(file, format: list.format) else {
                    library.blocklists[index].entryCount = 0
                    continue
                }
                listContents[list.id] = content
                listFiles[list.id] = file
                library.blocklists[index].entryCount = content.count
            }
            listFilesChanged = Set(listFiles.keys)
            listGeneration += 1
            ended = []
            endedChanged = true
            entryUse = [:]
            entryUseChanged = true
            listUse = [:]
            listUseChanged = true
            seedsListUse = false
            libraryDidChange()
            settingsDidChange()
            rulesDidChange()
            decideWaiting(ifModeWas: mode, at: now)
            reconsiderAlerts(at: now)
        }
    }
}
