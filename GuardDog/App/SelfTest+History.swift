#if DEBUG
import AppKit
import GuardDogKit

extension SelfTest {
    /// The Monitor's phase of seeing more: groupings, the filter bar, the chart, the history, the map, the log and hide
    /// rules, all with the sample traffic and the week of history the sample filter makes up.
    static func checkSeeingMore(_ app: AppModel, _ controller: MainWindowController) async {
        await showLayout(.details, app, controller)
        let monitor = app.monitor
        let list = controller.content.list

        // Groupings.
        monitor.grouping = .domain
        check("grouping by domain puts domains at the top of the list",
              await waitFor { !monitor.nodes.isEmpty && monitor.nodes.allSatisfy { if case .domain = $0.kind { true } else { $0.kind == .group(.incoming) || $0.kind == .group(.localNetwork) } } },
              monitor.nodes.prefix(4).map(\.id).joined(separator: ", "))
        let exampleDomain = monitor.nodes.first { $0.id == "d:example.com" }
        check("hosts of one domain share its row", (exampleDomain?.hostCount ?? 0) >= 1, "\(exampleDomain?.hostCount ?? 0)")
        monitor.grouping = .country
        check("grouping by country puts countries at the top, from the addresses' places",
              await waitFor { monitor.nodes.contains { $0.id == "c:US" } && monitor.nodes.contains { $0.id == "c:CH" } },
              monitor.nodes.map(\.id).joined(separator: ", "))
        monitor.grouping = .app
        check("grouping by app again (and macOS's row among the apps)",
              await waitFor { monitor.nodes.allSatisfy { if case .app = $0.kind { true } else { $0.isMacOS } } })
        check("the list shows the tree's rows", await waitFor { list.visibleRowCount >= monitor.nodes.count })

        // The filter bar and the search's tokens.
        monitor.direction = .incoming
        check("Incoming shows only incoming connections", await waitFor { !monitor.hosts.isEmpty && monitor.hosts.allSatisfy { $0.direction == .incoming } })
        monitor.direction = nil
        monitor.showsLocalNetwork = false
        check("hiding the local network hides connections to it (incoming ones are listed apart)",
              await waitFor { !monitor.hosts.isEmpty && monitor.hosts.allSatisfy { $0.group != .localNetwork } })
        monitor.showsLocalNetwork = true
        monitor.search = "country:ch"
        check("country:ch keeps the hosts in Switzerland", await waitFor { !monitor.hosts.isEmpty && monitor.hosts.allSatisfy { $0.geo?.country == "CH" } },
              monitor.hosts.map(\.name).joined(separator: ", "))
        monitor.search = "-app:Safari"
        check("-app:Safari leaves Safari out", await waitFor { !monitor.hosts.isEmpty && !monitor.apps.contains { $0.identity == SampleTraffic.safari } })
        monitor.search = ""

        // A country in the inspector narrows the list to it, and asking again shows every country. (The map chooses
        // places instead: SelfTest+Map.)
        monitor.toggleCountryFilter("DE")
        check("listing only a country's connections searches for it", monitor.search == "country:de" && monitor.countryFilter == "DE", monitor.search)
        monitor.toggleCountryFilter("DE")
        check("asking again shows every country", monitor.search.isEmpty, monitor.search)

        // The chart, live: five minutes, five seconds a bar.
        monitor.page = .fiveMinutes
        check("the chart has a bar every five seconds for five minutes, with traffic",
              await waitFor(6) { monitor.chart.count == 60 && monitor.chart.contains { $0.counts.received > 0 } }, "\(monitor.chart.count) bars")
        check("the live list isn't the history", !monitor.showsHistory)

        // The history: a day, and a week ago.
        monitor.page = .day
        check("a day's page lists the history", await waitFor(8) { monitor.showsHistory && !monitor.isLoadingHistory && !monitor.hosts.isEmpty },
              monitor.historyProblem ?? "\(monitor.hosts.count) hosts")
        check("a day's chart has 72 bars of 20 minutes", await waitFor { monitor.chart.count == 72 }, "\(monitor.chart.count)")
        let deniedExample = monitor.hosts.first { $0.name == "example.com" && $0.verdicts.denied > 0 }
        check("the history keeps what was denied (curl to example.com)", deniedExample != nil)
        let started = Date()
        monitor.page = .week
        monitor.pageBack()
        check("a week ago is still in the history", await waitFor(8) { !monitor.isLoadingHistory && !monitor.hosts.isEmpty && monitor.pageEnd != nil },
              monitor.historyProblem ?? "")
        check("a week of history comes back quickly", Date().timeIntervalSince(started) < 3, String(format: "%.1f s", Date().timeIntervalSince(started)))
        monitor.jumpToNow()
        monitor.page = .hour
        let hour = monitor.timeRange
        monitor.chosenRange = DateInterval(start: hour.end.addingTimeInterval(-600), end: hour.end)
        check("a range dragged across the chart shows the history of that time", await waitFor { monitor.showsHistory && !monitor.isLoadingHistory })
        monitor.chosenRange = nil
        monitor.page = .fiveMinutes
        check("Now shows the live list again", await waitFor { !monitor.showsHistory })

        // The log, in the drawer, follows the selection.
        app.settings.drawer = nil
        _ = await waitFor { !monitor.logVisible }
        controller.toggleLog(nil)
        check("View ▸ Show Log opens the log", await waitFor { app.settings.drawer == .log && monitor.logVisible })
        check("the log lists connections", await waitFor(6) { !monitor.log.isEmpty }, "\(monitor.log.count)")
        if let safari = monitor.allApps.first(where: { $0.identity == SampleTraffic.safari }) {
            monitor.selection = .app(safari.id)
            check("the log follows the selection", await waitFor(6) { !monitor.log.isEmpty && monitor.log.allSatisfy { $0.app.key == safari.id } })
            monitor.selection = nil
        }
        check("the sample's addresses have places", monitor.hosts.contains { $0.geo?.country != nil })
        controller.toggleLog(nil)
        check("Hide Log closes the drawer", await waitFor { app.settings.drawer == nil && !monitor.logVisible })
        controller.toggleLog(nil)

        // Hide rules: a hidden connection is decided but never listed or kept.
        if let host = monitor.hosts.first(where: { $0.direction == .outgoing }) {
            let rule = app.actions.rule(for: .host(app: host.app, host: host.id), action: .hide, duration: nil)
            check("Hide Connections makes a hide rule for the host", rule?.action == .hide && rule?.remote != .any)
        }
        let link = SampleFilterLink(presenter: nil)
        var opened = 0
        link.onEvents = { events in opened += events.count { if case .opened = $0 { true } else { false } } }
        _ = try? await link.connect(role: .app)
        _ = try? await link.send(.addRules([Rule(process: .any, direction: .both, action: .hide)]))
        opened = 0
        try? await Task.sleep(for: .seconds(4))
        check("a rule hiding everything leaves nothing listed", opened == 0, "\(opened) opened")
        if case let .log(entries)? = try? await link.send(.log(LogQuery(interval: DateInterval(start: Date().addingTimeInterval(-3.5), end: Date())))) {
            check("and no new connection in the history", entries.isEmpty, "\(entries.count) connections")
        } else {
            check("the sample filter's log answers", false)
        }
        link.disconnect()
    }
}
#endif
