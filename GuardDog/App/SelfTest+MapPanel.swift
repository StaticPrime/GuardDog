#if DEBUG
import AppKit
import GuardDogKit
import SwiftUI

/// The Map view's panel, in the Map layout, against the sample filter: it lists the Monitor's apps and their hosts,
/// in order; each row's control shows what the rules do with its connections (allowed, denied, some of each, a
/// blocklist) and makes the rule the list's Allow and Deny make, in place of the rule the other way, so the filter
/// decides the next connections as the control shows; choosing a row chooses it in the Monitor, for the map and the
/// inspector, and the keyboard works the list; the header's filters, the app focused on and the places chosen on the map
/// narrow it; the footer's totals and time controls go with the chart. The rules and what's shown end as they were.
extension SelfTest {
    static func checkMapPanel(_ app: AppModel, _ controller: MainWindowController) async {
        let monitor = app.monitor, state = app.state
        let kept = (layout: app.settings.monitorLayout, sidebar: monitor.sidebar, search: monitor.search, direction: monitor.direction, verdict: monitor.verdict,
                    grouping: monitor.grouping, page: monitor.page)
        monitor.sidebar = .allConnections
        monitor.search = ""
        monitor.direction = nil
        monitor.verdict = .all
        monitor.grouping = .app
        monitor.mapPlaces = []
        monitor.selection = nil
        monitor.showAll()
        monitor.page = .fiveMinutes
        monitor.jumpToNow()
        let rulesBefore = state.rules

        controller.showMapLayout(nil)
        let found = await waitFor(5, {
            guard let hosting = controller.content.mapSplit?.arrangedSubviews.first, controller.content.mapSplit?.isHidden == false else { return false }
            return outline(in: hosting)?.delegate is MapPanelController
        })
        if found, let hosting = controller.content.mapSplit?.arrangedSubviews.first, let outline = outline(in: hosting),
           let panel = outline.delegate as? MapPanelController {
            await checkPanelList(app, controller, panel, outline, hosting)
        } else {
            check("the Map view’s panel shows its list of apps", false)
        }

        // As it was: the rules made deleted, those they replaced back, and what's shown.
        let made = state.rules.filter { rule in !rulesBefore.contains { $0.id == rule.id } }.map(\.id)
        let replaced = rulesBefore.filter { rule in !state.rules.contains { $0.id == rule.id } }
        if !made.isEmpty { try? await state.delete(made) }
        if !replaced.isEmpty { try? await state.add(replaced) }
        check("…and the panel’s rules are taken back, the rules they replaced put back as they were",
              await waitFor { Set(state.rules.map(\.id)) == Set(rulesBefore.map(\.id)) }, "made \(made.count), replaced \(replaced.count)")
        panel(in: controller)?.options.order = .traffic
        controller.window?.makeFirstResponder(nil)
        app.settings.monitorLayout = kept.layout
        monitor.selection = nil
        monitor.mapPlaces = []
        monitor.showAll()
        monitor.sidebar = kept.sidebar
        monitor.search = kept.search
        monitor.direction = kept.direction
        monitor.verdict = kept.verdict
        monitor.grouping = kept.grouping
        monitor.page = kept.page
        monitor.jumpToNow()
    }

    private static func checkPanelList(_ app: AppModel, _ controller: MainWindowController, _ panel: MapPanelController, _ outline: MapPanelOutlineView,
                                       _ hosting: NSView) async {
        let monitor = app.monitor, state = app.state
        guard await waitFor(20, {
            monitor.apps.contains { summary in
                summary.identity == SampleTraffic.safari && ["www.example.com", "ads.example.net"].allSatisfy { name in summary.hosts.contains { $0.name == name } }
            } && monitor.apps.contains { $0.identity == SampleTraffic.mail }
        }), let safariApp = monitor.apps.first(where: { $0.identity == SampleTraffic.safari }),
            let mailApp = monitor.apps.first(where: { $0.identity == SampleTraffic.mail }),
            let www = safariApp.hosts.first(where: { $0.name == "www.example.com" }),
            let ads = safariApp.hosts.first(where: { $0.name == "ads.example.net" }) else {
            check("the sample lists Safari (with www.example.com and ads.example.net) and Mail, for the panel", false)
            return
        }
        let safari = safariApp.id, mail = mailApp.id
        let safariScope = MonitorSelection.app(safari), wwwScope = MonitorSelection.host(app: safari, host: www.id)
        func row(_ scope: MonitorSelection) -> MapPanelRow? { panel.row(for: scope) }
        func cell(_ scope: MonitorSelection) -> MapPanelCell? { row(scope).flatMap(panel.cell(for:)) }

        // What it lists: the Monitor's apps, each with its hosts, the busiest first; or by name.
        check("the panel lists the apps the Monitor lists, each with its hosts", await waitFor {
            Set(panel.appRows.map(\.appKey)) == Set(monitor.apps.map(\.id)) && panel.appRows.allSatisfy { row in
                Set(row.children.compactMap(\.host?.id)) == Set(monitor.app(row.appKey)?.hosts.map(\.id) ?? [])
            }
        }, "\(panel.appRows.count) rows for \(monitor.apps.count) apps")
        panel.options.order = .data
        check("…the apps with the most data first", await waitFor {
            zip(panel.rows, panel.rows.dropFirst()).allSatisfy { $0.sent + $0.received >= $1.sent + $1.received }
        })
        panel.options.order = .name
        check("…or by name", await waitFor {
            let names = panel.rows.map { MapPanelText.name(of: $0, monitor: monitor) }
            return zip(names, names.dropFirst()).allSatisfy { $0.localizedStandardCompare($1) != .orderedDescending }
        })
        panel.options.order = .traffic
        check("…a row for every host listed, and none more", await waitFor { hostRows(panel.rows).count == monitor.hosts.count },
              "\(hostRows(panel.rows).count) rows for \(monitor.hosts.count) hosts")

        // What the controls show: Safari is allowed by its rule, but the blocklist denies ads.example.net.
        guard let safariRow = row(safariScope) else {
            check("the panel has a row for Safari", false)
            return
        }
        panel.expand(safariRow)
        let allowsSafari = state.rules.first { $0.process.program?.identity == SampleTraffic.safari && $0.remote == .any && $0.action == .allow && $0.isEnabled }
        check("a host a rule allows shows allowed, one the blocklist denies shows the blocklist (with its badge)", await waitFor {
            row(wwwScope)?.toggle == .allowed(review: false) && row(.host(app: safari, host: ads.id))?.toggle == .blocklisted
                && cell(.host(app: safari, host: ads.id))?.badgeTexts.contains("Denied by a blocklist") == true
        }, "\(String(describing: row(wwwScope)?.toggle)), \(String(describing: row(.host(app: safari, host: ads.id))?.toggle))")
        check("…and Safari’s row has the Blocklist badge too, saying how many of its hosts a blocklist denies", await waitFor {
            cell(safariScope)?.badgeTexts.contains { $0.hasSuffix(" denied by a blocklist") } == true
        }, "\(cell(safariScope)?.badgeTexts ?? [])")
        check("…so Safari shows some of each, drawn so", await waitFor {
            if case let .mixed(allowed, denied, _) = row(safariScope)?.toggle { return allowed > 0 && denied > 0 && cell(safariScope)?.toggle.toggleState == row(safariScope)?.toggle }
            return false
        }, "\(String(describing: row(safariScope)?.toggle))")
        check("…and as Safari’s own rule allows it already, its control denies it: VoiceOver says “Deny Safari”, a host’s “Deny www.example.com for Safari”",
              allowsSafari != nil && cell(safariScope)?.toggle.accessibilityLabel() == "Deny Safari"
                  && cell(wwwScope)?.toggle.accessibilityLabel() == "Deny www.example.com for Safari"
                  && cell(safariScope)?.toggle.accessibilityCustomActions()?.map(\.name) == ["Allow Safari", "Deny Safari"],
              "\(String(describing: cell(safariScope)?.toggle.accessibilityLabel())), \(String(describing: cell(wwwScope)?.toggle.accessibilityLabel()))")
        check("…its value says what it is", cell(safariScope)?.toggle.accessibilityValue() as? String == "Some allowed, some denied")

        // Safari off: the list's Deny rule, in place of the rule that allowed it; new connections are denied.
        let turnedOff = Date()
        cell(safariScope)?.toggle.choose(.deny)
        let denied = await waitFor {
            state.rules.contains { $0.process.program?.identity == SampleTraffic.safari && $0.action == .deny && $0.remote == .any && $0.origin == .monitor }
                && !state.rules.contains { $0.id == allowsSafari?.id }
        }
        let denySafari = state.rules.first { $0.process.program?.identity == SampleTraffic.safari && $0.action == .deny && $0.remote == .any && $0.origin == .monitor }
        var expected = app.actions.rule(for: safariScope, action: .deny, duration: nil)
        if let denySafari {
            expected?.id = denySafari.id
            expected?.created = denySafari.created
            expected?.modified = denySafari.modified
            expected?.lastUsed = denySafari.lastUsed
            expected?.useCount = denySafari.useCount
        }
        check("turning Safari off makes the rule the list’s Deny makes, in place of the rule that allowed it",
              denied && denySafari != nil && denySafari == expected, "\(String(describing: denySafari?.sentence))")
        check("…its control and its hosts’ show denied, and press to allow (“Allow Safari”)", await waitFor {
            row(safariScope)?.toggle.side == .deny && (row(safariScope)?.children.allSatisfy { $0.toggle.side == .deny } ?? false)
                && cell(safariScope)?.toggle.accessibilityLabel() == "Allow Safari"
        }, "\(String(describing: row(safariScope)?.toggle))")
        check("…as the filter decides them", monitor.facts(for: www).flatMap { state.matchingRules($0).first?.rule.id } == denySafari?.id)
        check("…and Safari’s new connections are denied by the rule", await waitFor(30) {
            monitor.flows(for: safariScope).contains { $0.facts.started >= turnedOff && $0.verdict.action == .denied && $0.verdict.ruleID == denySafari?.id }
        })

        // One host on again: the narrower Allow rule, which comes before the app's Deny.
        cell(wwwScope)?.toggle.choose(.allow)
        let allowedHost = await waitFor {
            state.rules.contains {
                $0.process.program?.identity == SampleTraffic.safari && $0.action == .allow && $0.remote == .hosts(["www.example.com"]) && $0.origin == .monitor
            }
        }
        check("turning a host on under an app turned off makes the host’s Allow rule, and the app’s Deny stays",
              allowedHost && state.rules.contains { $0.id == denySafari?.id })
        check("…the host shows allowed and Safari some of each, as the narrower rule comes first", await waitFor {
            guard row(wwwScope)?.toggle == .allowed(review: false), case let .mixed(allowed, _, _) = row(safariScope)?.toggle else { return false }
            return allowed == 1 && monitor.facts(for: www).flatMap { state.matchingRules($0).first?.rule.remote } == .hosts(["www.example.com"])
        }, "\(String(describing: row(safariScope)?.toggle))")
        check("…and Safari’s control now allows it (“Allow Safari”)", cell(safariScope)?.toggle.accessibilityLabel() == "Allow Safari")

        // Safari on again, with VoiceOver's press: the list's Allow rule in place of the Deny.
        _ = cell(safariScope)?.toggle.accessibilityPerformPress()
        check("pressing Safari’s control with VoiceOver turns it on: the list’s Allow rule, in place of the Deny", await waitFor {
            !state.rules.contains { $0.id == denySafari?.id } && state.rules.contains {
                $0.process.program?.identity == SampleTraffic.safari && $0.action == .allow && $0.remote == .any && $0.direction == .both && $0.origin == .monitor
            }
        })
        check("…its hosts show allowed again, but for the one the blocklist denies", await waitFor {
            (row(safariScope)?.children ?? []).allSatisfy { $0.host?.id == ads.id ? $0.toggle == .blocklisted : $0.toggle.side == .allow }
        })

        // The keyboard: choosing rows, opening and closing them, Space and Escape.
        outline.window?.makeFirstResponder(outline)
        guard let mailRow = row(.app(mail)) else {
            check("the panel has a row for Mail", false)
            return
        }
        outline.selectRowIndexes(IndexSet(integer: outline.row(forItem: mailRow)), byExtendingSelection: false)
        check("choosing an app’s row chooses it in the Monitor", monitor.selection == .app(mail))
        check("…the map shows only its places", monitor.mapHosts(in: .app(mail)).allSatisfy { $0.app == mail }
              && MapPlace.places(of: monitor.mapHosts(in: .app(mail)), rates: monitor.rates).count == 1)
        check("…and the inspector shows it", monitor.node(for: .app(mail))?.hostCount == mailApp.hosts.count)
        let mailWasAllowed = mailRow.toggle.side == .allow
        let mailRule = UUID(uuidString: "5A3B1E00-0002-4000-8000-000000000002")!
        let hadMailRule = state.rules.contains { $0.id == mailRule }
        key(outline, 49, " ")
        let spaceDenied = await waitFor {
            row(.app(mail))?.toggle.side == .deny
                && state.rules.contains { $0.process.program?.identity == SampleTraffic.mail && $0.action == .deny && $0.remote == .any && $0.origin == .monitor }
        }
        check("Space flips the chosen row’s control: Mail allowed by its rule is denied", mailWasAllowed && spaceDenied,
              "\(String(describing: row(.app(mail))?.toggle))")
        check("…turning off an app takes the place of the rules that allowed only some of its connections (Mail’s to its servers)",
              hadMailRule && !state.rules.contains { $0.id == mailRule })
        key(outline, 49, " ")
        check("…and Space again allows it", await waitFor {
            row(.app(mail))?.toggle.side == .allow
                && !state.rules.contains { $0.process.program?.identity == SampleTraffic.mail && $0.action == .deny }
        }, "\(String(describing: row(.app(mail))?.toggle))")
        panel.expand(mailRow, false)
        key(outline, 124, String(Character(UnicodeScalar(UInt32(NSRightArrowFunctionKey))!)), [.numericPad, .function])
        check("→ opens the chosen app’s row", outline.isItemExpanded(mailRow))
        key(outline, 125, String(Character(UnicodeScalar(UInt32(NSDownArrowFunctionKey))!)), [.numericPad, .function])
        let firstMailHost = mailRow.children.first
        check("↓ chooses the next row, its first host, in the Monitor", firstMailHost.map { monitor.selection == $0.scope } ?? false,
              "\(String(describing: monitor.selection))")
        if let host = firstMailHost?.host {
            check("…the map showing that host alone", monitor.mapHosts(in: .host(app: mail, host: host.id)).map(\.id) == [host.id])
        }
        key(outline, 126, String(Character(UnicodeScalar(UInt32(NSUpArrowFunctionKey))!)), [.numericPad, .function])
        key(outline, 123, String(Character(UnicodeScalar(UInt32(NSLeftArrowFunctionKey))!)), [.numericPad, .function])
        check("↑ goes back to the app, ← closes it", monitor.selection == .app(mail) && !outline.isItemExpanded(mailRow))
        key(outline, 53, "\u{1B}")
        check("Escape lets go of the row: nothing’s chosen in the Monitor", outline.selectedRow < 0 && monitor.selection == nil)
        outline.selectRowIndexes(IndexSet(integer: outline.row(forItem: mailRow)), byExtendingSelection: false)
        click(outline, row: outline.row(forItem: mailRow))
        check("…and so does clicking the chosen row again", outline.selectedRow < 0 && monitor.selection == nil, "\(String(describing: monitor.selection))")

        // Arranged by domain, the list has no row for an app alone: the inspector still shows the app chosen here.
        monitor.grouping = .domain
        outline.selectRowIndexes(IndexSet(integer: outline.row(forItem: safariRow)), byExtendingSelection: false)
        check("with the list arranged by domain, an app chosen in the panel still shows in the inspector",
              await waitFor { monitor.node(for: safariScope)?.hostCount == monitor.app(safari)?.hosts.count })
        monitor.grouping = .app
        monitor.selection = wwwScope
        check("a host chosen elsewhere is chosen in the panel, its app open", await waitFor {
            outline.selectedRow >= 0 && (outline.item(atRow: outline.selectedRow) as? MapPanelRow)?.id == "h:" + www.id && outline.isItemExpanded(safariRow)
        })
        monitor.selection = nil

        // A host's control on its own: off and on.
        guard let smtp = mailApp.hosts.first(where: { $0.name == "smtp.mail.example.net" }) else {
            check("Mail has its smtp host", false)
            return
        }
        let smtpScope = MonitorSelection.host(app: mail, host: smtp.id)
        panel.expand(mailRow)
        _ = await waitFor { cell(smtpScope) != nil }
        cell(smtpScope)?.toggle.choose(.deny)
        check("turning one host off denies it alone (“Deny smtp.mail.example.net for Mail”), the app shows some of each", await waitFor {
            guard row(smtpScope)?.toggle == .denied(review: false), case .mixed = row(.app(mail))?.toggle else { return false }
            return state.rules.contains { $0.action == .deny && $0.remote == .hosts(["smtp.mail.example.net"]) && $0.direction == .outgoing }
        }, "\(String(describing: row(smtpScope)?.toggle))")
        check("…and its control allows it again (“Allow smtp.mail.example.net for Mail”)",
              cell(smtpScope)?.toggle.accessibilityLabel() == "Allow smtp.mail.example.net for Mail")
        cell(smtpScope)?.toggle.choose(.allow)
        check("…which turns it on, in place of the Deny", await waitFor {
            row(smtpScope)?.toggle.side == .allow && !state.rules.contains { $0.action == .deny && $0.remote == .hosts(["smtp.mail.example.net"]) }
        })

        await checkChoosingSeveral(app, controller, panel, outline, hosting, safari: safariApp, mail: mailApp, www: www, ads: ads, smtp: smtp)
        await checkPanelNarrowing(app, panel, hosting, safari: safariApp, mail: mail)
        checkPanelSpeed(app)
    }

    /// Several rows chosen: ⇧-click and ⌘-click, as the Monitor and the map show what they cover together (with none
    /// chosen, everything); what's chosen elsewhere chosen here; the context menu and Space for every row chosen.
    private static func checkChoosingSeveral(_ app: AppModel, _ controller: MainWindowController, _ panel: MapPanelController,
                                             _ outline: MapPanelOutlineView, _ hosting: NSView, safari: AppSummary, mail: AppSummary,
                                             www: HostSummary, ads: HostSummary, smtp: HostSummary) async {
        let monitor = app.monitor, state = app.state
        let view = (hosting as? NSHostingView<MapConnectionsPanel>)?.rootView
        // By name, so the rows stay put as the traffic changes, every app closed.
        panel.options.order = .name
        monitor.selection = nil
        _ = await waitFor {
            let names = panel.rows.map { MapPanelText.name(of: $0, monitor: monitor) }
            return outline.selectedRowIndexes.isEmpty && zip(names, names.dropFirst()).allSatisfy { $0.localizedStandardCompare($1) != .orderedDescending }
        }
        panel.rows.forEach { panel.expand($0, false) }
        outline.window?.makeFirstResponder(outline)
        let apps = panel.rows.filter(\.isApp)
        guard apps.count >= 4, let safariRow = panel.row(for: .app(safari.id)), let mailRow = panel.row(for: .app(mail.id)) else {
            check("the panel lists Safari, Mail and two more apps, to choose several", false)
            return
        }
        func index(_ row: MapPanelRow?) -> Int { row.map(outline.row(forItem:)) ?? -1 }
        func chosen() -> [String] { panel.chosenRows.map(\.id) }
        func ids(_ rows: [MapPanelRow]) -> [String] { rows.map(\.id) }
        func choose(_ rows: [MapPanelRow], adding: Bool = false) {
            outline.selectRowIndexes(IndexSet(rows.map(index)), byExtendingSelection: adding)
        }

        // ⇧-click and ⌘-click are AppKit's, which works them only in the key window (the self-test's needn't be): the
        // rows are chosen here as they choose them.
        check("the panel lets several rows be chosen, or none", outline.allowsMultipleSelection && outline.allowsEmptySelection)
        choose([apps[0]])
        choose(Array(apps[0...2]))
        check("the rows between chosen, as ⇧-click chooses them: the Monitor shows them all",
              chosen() == ids(Array(apps[0...2])) && monitor.selections == apps[0...2].map(\.scope), "\(chosen())")
        choose([apps[3]], adding: true)
        check("a row added, as ⌘-click adds it", chosen() == ids(Array(apps[0...3])) && monitor.selections == apps[0...3].map(\.scope), "\(chosen())")
        outline.deselectRow(index(apps[1]))
        check("…and one taken away, as ⌘-click takes it", chosen() == ids([apps[0], apps[2], apps[3]])
                  && monitor.selections == [apps[0], apps[2], apps[3]].map(\.scope), "\(chosen())")
        click(outline, row: index(apps[2]))
        check("a click on one of the rows chosen chooses it alone", chosen() == [apps[2].id] && monitor.selections == [apps[2].scope], "\(chosen())")
        outline.deselectRow(index(apps[2]))
        check("the only row chosen taken away, as ⌘-click takes it: nothing’s chosen in the Monitor, so it shows everything",
              outline.selectedRowIndexes.isEmpty && monitor.selections.isEmpty)
        choose([apps[0]])
        key(outline, 125, String(Character(UnicodeScalar(UInt32(NSDownArrowFunctionKey))!)), [.numericPad, .function, .shift])
        // (The next row may be macOS's, which chooses its programs.)
        let pair = [apps[0]] + [outline.item(atRow: index(apps[0]) + 1) as? MapPanelRow].compactMap { $0 }
        check("⇧↓ chooses the next row too", chosen() == ids(pair) && pair.count == 2 && monitor.selections == pair.flatMap(\.scopes), "\(chosen())")
        key(outline, 53, "\u{1B}")
        check("Escape lets go of them all", outline.selectedRowIndexes.isEmpty && monitor.selections.isEmpty)

        // The map: every place with none chosen; with two apps chosen, their places and no others.
        func places(_ apps: Set<String>?) -> Set<String> {
            Set(MapPlace.places(of: monitor.mapHosts.filter { apps?.contains($0.app) ?? true }, rates: monitor.rates).map(\.id))
        }
        check("with none chosen, the map shows every place", await waitFor { mapPlaceIDs(controller) == places(nil) },
              "\(mapPlaceIDs(controller)?.count ?? -1) of \(places(nil).count)")
        choose([safariRow])
        choose([mailRow], adding: true)
        let two: Set<String> = [safari.id, mail.id]
        check("with Safari and Mail chosen, the Monitor shows them both, and the map exactly their places", await waitFor {
            Set(monitor.selections) == [.app(safari.id), .app(mail.id)] && !places(two).isEmpty && mapPlaceIDs(controller) == places(two)
        }, "\(mapPlaceIDs(controller)?.count ?? -1) places shown, \(places(two).count) theirs")
        check("…and the footer says what it counts, in the order chosen: “Safari and Mail”, with ✕", view?.chosen == "Safari and Mail",
              view?.chosen ?? "nothing")
        view?.chooseNone()
        check("…which chooses none, so everything counts again", await waitFor {
            monitor.selections.isEmpty && outline.selectedRowIndexes.isEmpty && view?.chosen == nil && mapPlaceIDs(controller) == places(nil)
        })

        // Chosen elsewhere (in Details, say): chosen here, without the panel choosing again.
        let wwwScope = MonitorSelection.host(app: safari.id, host: www.id), smtpScope = MonitorSelection.host(app: mail.id, host: smtp.id)
        monitor.selections = [wwwScope, .app(mail.id)]
        check("rows chosen in the Monitor are chosen in the panel, the app of a host chosen open", await waitFor {
            Set(chosen()) == ["h:" + www.id, mailRow.id] && outline.isItemExpanded(safariRow)
        }, "\(chosen())")
        _ = await waitFor(0.5) { false }
        check("…and the Monitor’s choice stays as it was made", monitor.selections == [wwwScope, .app(mail.id)], "\(monitor.selections)")

        // The context menu on a row chosen with others: for them all. On a row not chosen: that row alone.
        monitor.selections = [wwwScope, smtpScope]
        _ = await waitFor { Set(chosen()) == ["h:" + www.id, "h:" + smtp.id] }
        let menu = NSMenu()
        panel.fill(menu, clickedRow: index(panel.row(for: smtpScope)))
        check("right-clicking one of several rows chosen keeps them chosen, its menu for them all",
              Set(chosen()) == ["h:" + www.id, "h:" + smtp.id] && menu.item(withTitle: "Copy Names") != nil && menu.item(withTitle: "Copy Domains") != nil
                  && menu.item(withTitle: "New Rule…") == nil && menu.item(withTitle: "Focus on This") == nil, menu.items.map(\.title).joined(separator: ", "))
        let denyForever = menu.item(withTitle: "Deny")?.submenu?.item(withTitle: "Forever")
        (denyForever?.representedObject as? MenuAction)?.run()
        check("…whose Deny ▸ Forever denies each of them, with the rule the list’s Deny makes for each", await waitFor {
            panel.row(for: wwwScope)?.toggle == .denied(review: false) && panel.row(for: smtpScope)?.toggle == .denied(review: false)
                && state.rules.contains { $0.action == .deny && $0.remote == .hosts(["www.example.com"]) && $0.origin == .monitor }
                && state.rules.contains { $0.action == .deny && $0.remote == .hosts(["smtp.mail.example.net"]) && $0.origin == .monitor }
        }, "\(String(describing: panel.row(for: wwwScope)?.toggle)), \(String(describing: panel.row(for: smtpScope)?.toggle))")
        key(outline, 49, " ")
        check("Space flips the rows chosen together: both denied, both allowed again, in place of the Denies", await waitFor {
            panel.row(for: wwwScope)?.toggle.side == .allow && panel.row(for: smtpScope)?.toggle.side == .allow
                && !state.rules.contains { $0.action == .deny && [.hosts(["www.example.com"]), .hosts(["smtp.mail.example.net"])].contains($0.remote) }
        })
        if let wwwRow = panel.row(for: wwwScope), let adsRow = panel.row(for: .host(app: safari.id, host: ads.id)) {
            let flip = MapPanelController.flip([wwwRow, adsRow])
            check("…and with one allowed and one not, Space allows the one that isn’t", flip.action == .allow && ids(flip.rows) == [adsRow.id])
        }
        let together = app.actions.switchChange([.app(safari.id), wwwScope], allow: false)
        check("an app and one of its hosts turned off together: the app’s rule alone, as the list’s Deny makes, and the host’s own Allow goes",
              together?.add.map(\.remote) == [.any] && state.rules.contains { rule in
                  together?.delete.contains(rule.id) == true && rule.remote == .hosts(["www.example.com"]) && rule.action == .allow
              }, "\(together?.add.map(\.sentence) ?? [])")
        panel.fill(menu, clickedRow: index(safariRow))
        check("right-clicking a row that isn’t chosen chooses it alone, its menu for it",
              chosen() == [safariRow.id] && monitor.selections == [.app(safari.id)] && menu.item(withTitle: "New Rule…") != nil)
        monitor.selection = nil
        panel.options.order = .traffic
    }

    /// The header's filters, the app focused on, the places chosen on the map, and the footer. (SwiftUI's elements aren't
    /// there for the self-test to press: it does what the header's capsules do, and reads what the header says; the
    /// search field's menus are AppKit's, and their items are chosen.)
    private static func checkPanelNarrowing(_ app: AppModel, _ panel: MapPanelController, _ hosting: NSView, safari: AppSummary, mail: String) async {
        let monitor = app.monitor
        guard let view = (hosting as? NSHostingView<MapConnectionsPanel>)?.rootView else {
            check("the Map layout shows the panel’s view", false)
            return
        }
        // The places chosen on the map: only their apps and hosts, and a capsule that lets go of them.
        if let host = safari.hosts.first(where: { $0.name == "www.pugglesoft.com" }), let place = host.mapLocation?.key {
            monitor.mapPlaces = [place]
            check("places chosen on the map narrow the panel to their apps and hosts", await waitFor {
                panel.rows.map(\.appKey) == [safari.id] && panel.rows.first?.children.compactMap(\.host?.name) == ["www.pugglesoft.com"]
            }, "\(panel.rows.map { MapPanelText.name(of: $0, monitor: monitor) })")
            check("…saying so in the header: “Only Frankfurt am Main”", view.places == "Only Frankfurt am Main", view.places ?? "nothing")
            view.showEveryPlace()
            check("…whose ✕ shows every place again", await waitFor {
                monitor.mapPlaces.isEmpty && panel.appRows.count == monitor.apps.count && panel.rows.count > 1
            })
        } else {
            check("the sample has a host in Frankfurt am Main", false)
        }

        // Focused on one app: the header names it, and ✕ shows them all.
        monitor.sidebar = .app(mail)
        check("focused on one app, the panel lists it alone, open, and names it in the header", await waitFor {
            panel.rows.map(\.appKey) == [mail] && panel.rows.first.map(panel.outlineView.isItemExpanded) == true && view.focusedApp == mail
        })
        view.showAllApps()
        check("…whose ✕ shows all the apps again", await waitFor { monitor.sidebar == .allConnections && panel.rows.count > 1 })

        // The search field's direction and verdict menus (more in `checkMapSearch`).
        guard let bar = searchBar(in: hosting) else {
            check("the panel has its search field, with its menus", false)
            return
        }
        choose("Incoming", from: .direction, in: bar)
        check("the direction menu’s Incoming lists only connections other computers make", await waitFor {
            monitor.direction == .incoming && !hostRows(panel.rows).isEmpty && hostRows(panel.rows).allSatisfy { $0.direction == .incoming }
        })
        choose("Incoming", from: .direction, in: bar)
        check("…and off again", await waitFor { monitor.direction == nil })
        choose("Denied", from: .verdict, in: bar)
        check("the verdict menu’s Denied lists only what was denied", await waitFor {
            monitor.verdict == .denied && !hostRows(panel.rows).isEmpty && hostRows(panel.rows).allSatisfy { $0.verdicts.denied > 0 }
        })
        choose("Denied", from: .verdict, in: bar)
        check("…and off again", await waitFor { monitor.verdict == .all })
        monitor.toggleFromNow()
        check("From Now lists only what happens from now on, as the Monitor does", await waitFor {
            monitor.fromNow != nil && Set(panel.appRows.map(\.appKey)) == Set(monitor.apps.map(\.id))
        })
        monitor.toggleFromNow()
        check("…and off again", await waitFor { monitor.fromNow == nil })

        // The footer: the totals of the time the chart shows (the page, or the range dragged across it), and that time.
        let all = monitor.chart.reduce((sent: UInt64(0), received: UInt64(0))) { ($0.sent + $1.counts.sent, $0.received + $1.counts.received) }
        let totals = MonitorChartPanel.totals(monitor)
        check("the footer’s tiles total the page the chart shows", totals.sent == all.sent && totals.received == all.received)
        if let last = monitor.chart.last {
            monitor.chosenRange = DateInterval(start: last.start, duration: monitor.chartStep)
            let ranged = MonitorChartPanel.totals(monitor)
            check("…or the range dragged across it", ranged.sent == last.counts.sent && ranged.received == last.counts.received)
            monitor.chosenRange = nil
        }
        let end = Date().addingTimeInterval(-3_600)
        check("the time shown, in words: “Last 5 minutes”, “Last hour”, “Last 52 weeks”, or when",
              MonitorChartPanel.shown(.fiveMinutes, endingAt: nil) == "Last 5 minutes" && MonitorChartPanel.shown(.hour, endingAt: nil) == "Last hour"
                  && MonitorChartPanel.shown(.year, endingAt: nil) == "Last 52 weeks"
                  && MonitorChartPanel.shown(.hour, endingAt: end) == MonitorChartPanel.describe(ChartPage.hour.interval(endingAt: end)))
    }

    /// What the controls show is worked out once per change of the rules: hundreds of hosts take next to nothing on the
    /// panel's reloads, twice a second.
    private static func checkPanelSpeed(_ app: AppModel) {
        guard let safari = app.monitor.allApps.first(where: { $0.identity == SampleTraffic.safari }) else { return }
        let now = Date()
        let hosts = (0..<600).map { index in
            HostSummary(id: HostKey(app: safari.id, direction: .outgoing, name: "h\(index).example.com").id, app: safari.id, name: "h\(index).example.com",
                        direction: .outgoing, addresses: ["192.0.2.\(index % 250 + 1)"], ports: [443], transports: [.tcp], scope: .internet, viaNames: [],
                        verdicts: VerdictTally(), openConnections: 1, totalConnections: 1, sent: 100, received: 1_000, firstSeen: now, lastActivity: now)
        }
        let standings = RuleStandings()
        let first = Date()
        let states = standings.states(for: hosts, monitor: app.monitor, state: app.state)
        let firstTime = Date().timeIntervalSince(first)
        let again = Date()
        for _ in 0..<10 { _ = standings.states(for: hosts, monitor: app.monitor, state: app.state) }
        let againTime = Date().timeIntervalSince(again) / 10
        check("600 hosts’ controls are worked out in a moment, and on each reload after that in next to no time",
              states.count == hosts.count && firstTime < 1 && againTime < 0.02, String(format: "%.0f ms, then %.1f ms", firstTime * 1_000, againTime * 1_000))
    }

    // MARK: Helpers

    /// The Map layout's panel's list.
    private static func panel(in controller: MainWindowController) -> MapPanelController? {
        controller.content.mapSplit?.arrangedSubviews.first.flatMap(outline(in:))?.delegate as? MapPanelController
    }

    /// The panel's list, in its SwiftUI view.
    private static func outline(in view: NSView) -> MapPanelOutlineView? {
        if let found = view as? MapPanelOutlineView { return found }
        for subview in view.subviews {
            if let found = outline(in: subview) { return found }
        }
        return nil
    }

    /// A key pressed in the list.
    private static func key(_ outline: NSOutlineView, _ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: outline.window?.windowNumber ?? 0, context: nil, characters: characters,
                                           charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { return }
        outline.keyDown(with: event)
    }

    /// A click on a row's name, as the pointer makes it (its mouse-up waiting in the queue, for the list's tracking).
    private static func click(_ outline: NSOutlineView, row: Int) {
        guard let window = outline.window, row >= 0 else { return }
        let rect = outline.rect(ofRow: row)
        let point = outline.convert(NSPoint(x: rect.minX + 60, y: rect.midY), to: nil)
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
        }
        guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
        NSApp.postEvent(up, atStart: true)
        outline.mouseDown(with: down)
    }

    /// The places the main window's map shows.
    private static func mapPlaceIDs(_ controller: MainWindowController) -> Set<String>? {
        func containers(_ view: NSView) -> [MapContainerView] {
            if let container = view as? MapContainerView { return [container] }
            return view.subviews.flatMap(containers)
        }
        guard let content = controller.window?.contentView else { return nil }
        let map = containers(content).first { !$0.isHiddenOrHasHiddenAncestor && $0.controller != nil }?.controller
        return map.map { Set($0.content.places.map(\.id)) }
    }
}
#endif
