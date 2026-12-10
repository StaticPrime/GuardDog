#if DEBUG
import AppKit
import Carbon.HIToolbox
import GuardDogKit
import SwiftUI

/// `-GDSelfCheck YES`: checks GuardDog Helper with the sample traffic, printing `HELPERCHECK PASS` or `HELPERCHECK FAIL`
/// for each check, then `HELPERCHECK DONE` and quits: the menu bar icon's styles and colors, Deny for 5 Minutes, the
/// blocked apps' menus, the links into GuardDog's app (caught, never opened), the sound switch, the panel staying where
/// it opens, the icon's menu and Check for Updates…, the update check, the keyboard shortcuts, and the panel keeping its
/// width and margins whatever it shows, its chart's times included. Sample runs keep preferences of their own, so the
/// person's aren't touched.
@MainActor
enum HelperSelfCheck {
    private static var passed = 0
    private static var failed = 0
    /// The links the panel would have opened GuardDog's app at.
    private static var links: [AppLink] = []
    /// The shortcuts pressed while the check listens for them.
    private static var pressed: [GlobalHotKeys.Action] = []

    static func run(_ helper: HelperDelegate) async {
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "GuardDog Helper self-check")
        helper.opensLink = { links.append($0) }
        await checkConnection(helper)
        checkIcons()
        await checkDenyForAWhile(helper)
        checkBlockedChoices(helper)
        checkLinks(helper)
        checkSoundSwitch(helper)
        checkPanelStaysPut(helper)
        checkIconMenu(helper)
        await checkPanelUnderIcon(helper)
        await checkHiddenIcon(helper)
        checkShortcuts(helper)
        checkUpdates(helper)
        await checkSteadyWidth(helper)
        checkChartLabels()
        ProcessInfo.processInfo.endActivity(activity)
        print("HELPERCHECK DONE \(passed) passed, \(failed) failed")
        fflush(stdout)
        exit(failed == 0 ? 0 : 1)
    }

    private static func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
        if condition {
            passed += 1
            print("HELPERCHECK PASS \(name)")
        } else {
            failed += 1
            let extra = detail()
            print("HELPERCHECK FAIL \(name)" + (extra.isEmpty ? "" : " — \(extra)"))
        }
        fflush(stdout)
    }

    private static func waitFor(_ seconds: Double = 5, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return true
    }

    // MARK: The filter

    private static func checkConnection(_ helper: HelperDelegate) async {
        let connected = await waitFor(15) { helper.model.connection == .connected && helper.state.isLoaded }
        check("GuardDog Helper reaches the sample filter", connected)
        // Asked until the history has the busiest apps, as the open panel asks every five seconds: the first answer can
        // come before the last five minutes have any traffic, and a question still on its way makes another wait.
        let traffic = await waitFor(10) {
            helper.traffic.refresh(helper.currentLink)
            return !helper.traffic.chart.isEmpty && !helper.traffic.topApps.isEmpty
        }
        check("the panel's chart and busiest apps come from the filter's history", traffic,
              "\(helper.traffic.chart.count) bars, \(helper.traffic.topApps.count) apps")
        let history = await waitFor(8) { helper.iconHistory.rates.contains { $0.sent > 0 || $0.received > 0 } }
        check("the icon's chart keeps the last five minutes, five seconds a bar", history && helper.iconHistory.rates.count == RateHistory.count,
              "\(helper.iconHistory.rates.count) bars")
    }

    // MARK: The icon

    private static func checkIcons() {
        let history = sampleHistory()
        for style in HelperPreferences.IconStyle.allCases {
            for inColor in style.showsTraffic ? [false, true] : [false] {
                let image = MenuBarIcon.image(glyph: .asking, description: "GuardDog: asking", style: style, inColor: inColor,
                                              flashing: false, sent: 12_000, received: 480_000, history: history)
                guard style.showsTraffic else {
                    check("the Shield icon is the shield alone, in the menu bar's color", image.isTemplate && image.size.height == MenuBarIcon.height
                          && image.size.width <= 22 && image.accessibilityDescription == "GuardDog: asking", "\(image.size)")
                    continue
                }
                let name = "the \(style.title) icon " + (inColor ? "in color" : "in black and white")
                check("\(name) is 18 points high and narrow enough for a full menu bar", image.size.height == MenuBarIcon.height && image.size.width <= 90,
                      "\(image.size)")
                check("\(name) is " + (inColor ? "drawn in its own colors" : "a template that macOS colors for the menu bar"), image.isTemplate == !inColor)
                let description = image.accessibilityDescription ?? ""
                check("\(name) tells VoiceOver the rates", description.contains("Sending") && description.contains("receiving"), description)
            }
        }
        let graphic = 21
        let chart = tally(MenuBarIcon.image(glyph: .silent, description: "", style: .glyphAndChart, inColor: true, flashing: false,
                                            sent: 0, received: 0, history: history), fromX: graphic)
        check("the chart icon in color draws data sent above the line in orange, received below it in blue",
              chart.top.orange > 0 && chart.top.blue == 0 && chart.bottom.blue > 0 && chart.bottom.orange == 0, "\(chart)")
        let meter = MenuBarIcon.image(glyph: .silent, description: "", style: .glyphAndBars, inColor: true, flashing: false,
                                      sent: 2_000_000, received: 2_000_000, history: history)
        let sentBar = tally(meter, fromX: graphic, toX: graphic + 4), receivedBar = tally(meter, fromX: graphic + 6)
        check("the meter icon in color fills the sent bar in orange, the received bar in blue",
              sentBar.all.orange > 0 && sentBar.all.blue == 0 && receivedBar.all.blue > 0 && receivedBar.all.orange == 0, "\(sentBar) \(receivedBar)")
        let quiet = tally(MenuBarIcon.image(glyph: .silent, description: "", style: .glyphAndBars, inColor: true, flashing: false,
                                            sent: 0, received: 0, history: history), fromX: graphic)
        check("the meter's bars are empty while nothing flows", quiet.all.orange == 0 && quiet.all.blue == 0, "\(quiet)")
        let template = tally(MenuBarIcon.image(glyph: .silent, description: "", style: .glyphAndChart, inColor: false, flashing: false,
                                               sent: 0, received: 0, history: history), fromX: 0)
        check("the chart icon in black and white is drawn in black alone, for macOS to color", template.drawn > 0 && template.colored == 0,
              "\(template)")
        let flashing = tally(MenuBarIcon.image(glyph: .asking, description: "", style: .glyphAndBars, inColor: true, flashing: true,
                                               sent: 0, received: 0, history: history), fromX: 0, toX: 18)
        check("the shield in a color icon turns red as a connection is denied", flashing.red > 0, "\(flashing)")
        // Told apart at a glance in black or white alone: each state's shield differs from every other's by more than
        // a few pixels, on a screen with a pixel to a point and on one with two.
        for scale in [1, 2] {
            let drawings = MenuBarIcon.Glyph.allCases.map { glyph in
                opacity(MenuBarIcon.image(glyph: glyph, description: "", style: .glyph, inColor: false, flashing: false,
                                          sent: 0, received: 0, history: history), scale: scale)
            }
            let tallest = drawings.map(\.rows).min() ?? 0
            var fewest = Int.max
            for (index, drawing) in drawings.enumerated() {
                for other in drawings[(index + 1)...] {
                    fewest = min(fewest, zip(drawing.alpha, other.alpha).count { abs(Int($0) - Int($1)) > 128 })
                }
            }
            check("each state's shield is 16 points tall or more and looks unlike the others, \(scale) pixel\(scale == 1 ? "" : "s") a point",
                  tallest >= 16 * scale && fewest >= 6 * scale * scale, "\(tallest) rows, \(fewest) pixels apart")
        }
    }

    /// How opaque each of an icon's pixels is, drawn `scale` pixels to a point, and how many rows it covers.
    private static func opacity(_ image: NSImage, scale: Int) -> (alpha: [UInt8], rows: Int) {
        let width = Int(image.size.width) * scale, height = Int(image.size.height) * scale
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return ([], 0) }
        // Sized in points before its context is made, so the context draws `scale` pixels to a point.
        rep.size = image.size
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return ([], 0) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        var alpha: [UInt8] = [], rows = 0
        for y in 0..<height {
            let row = (0..<width).map { UInt8(((rep.colorAt(x: $0, y: y)?.alphaComponent ?? 0) * 255).rounded()) }
            if row.contains(where: { $0 > 64 }) { rows += 1 }
            alpha += row
        }
        return (alpha, rows)
    }

    /// Five minutes of made-up rates, rising and falling.
    private static func sampleHistory() -> RateHistory {
        var history = RateHistory()
        let start = Date().addingTimeInterval(-300)
        for second in stride(from: 0.0, through: 300, by: 1) {
            let wave = (sin(second / 23) + 1) / 2
            let burst = second.truncatingRemainder(dividingBy: 40) < 25 ? 1.0 : 0.2
            history.add(sent: 4_000 + 60_000 * wave, received: 30_000 + 900_000 * (1 - wave) * burst, at: start.addingTimeInterval(second))
        }
        return history
    }

    /// Counts of an icon's pixels by color, drawn for a light menu bar: in its top rows, its bottom rows, and all of it.
    private struct Tally: CustomStringConvertible {
        struct Part { var orange = 0, blue = 0 }
        var top = Part(), bottom = Part(), all = Part()
        var red = 0
        /// Pixels drawn at all, and those that aren't black.
        var drawn = 0, colored = 0

        var description: String {
            "top \(top.orange) orange \(top.blue) blue, bottom \(bottom.orange) orange \(bottom.blue) blue, red \(red), drawn \(drawn), colored \(colored)"
        }
    }

    private static func tally(_ image: NSImage, fromX: Int, toX: Int? = nil) -> Tally {
        var tally = Tally()
        let width = Int(image.size.width), height = Int(image.size.height)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return tally }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        }
        NSGraphicsContext.restoreGraphicsState()
        for y in 0..<height {
            for x in max(0, fromX)..<min(width, toX ?? width) {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.alphaComponent > 0.4 else { continue }
                let r = color.redComponent, g = color.greenComponent, b = color.blueComponent
                tally.drawn += 1
                if max(r, g, b) > 0.15 { tally.colored += 1 }
                let orange = r > 0.6 && g > 0.2 && g < 0.75 && b < 0.35
                let blue = b > 0.45 && b > r + 0.2
                if r > 0.7 && g < 0.35 && b < 0.35 { tally.red += 1 }
                // Rows from the top: the line is in the middle, and the rows next to it are left out.
                if orange { tally.all.orange += 1 }
                if blue { tally.all.blue += 1 }
                if y < height / 2 - 1 {
                    if orange { tally.top.orange += 1 }
                    if blue { tally.top.blue += 1 }
                } else if y > height / 2 {
                    if orange { tally.bottom.orange += 1 }
                    if blue { tally.bottom.blue += 1 }
                }
            }
        }
        return tally
    }

    // MARK: The panel's actions

    private static func checkDenyForAWhile(_ helper: HelperDelegate) async {
        guard let identity = helper.traffic.topApps.map(\.identity).first(where: { !$0.isUnknown }) else {
            check("Deny for 5 Minutes has a busiest app to deny", false)
            return
        }
        let before = Set(helper.state.rules.map(\.id))
        helper.denyForAWhile(identity)
        var made: Rule?
        let found = await waitFor(5) {
            made = helper.state.rules.first { !before.contains($0.id) }
            return made != nil
        }
        check("Deny for 5 Minutes makes a rule for \(identity.displayName)", found)
        guard let rule = made else { return }
        let ends = rule.lifetime.endDate?.timeIntervalSinceNow ?? 0
        check("…that denies everything it does, any server, both ways, ahead of other rules, for five minutes",
              rule.process == .program(ProgramMatch(identity: identity)) && rule.action == .deny && rule.direction == .both && rule.remote == .any
                  && rule.priority == .high && rule.isEnabled && ends > 280 && ends <= 300, rule.sentence)
        helper.cancel(rule)
        check("…and Cancel takes it away again", await waitFor(5) { !helper.state.rules.contains { $0.id == rule.id } })
    }

    /// Made-up blocked connections: one a blocklist denied (twice), one a rule denied, one to an address with no name.
    private static func madeUpBlocked(_ app: ProcessIdentity) -> [HelperModel.Blocked] {
        func blocked(_ host: String?, _ address: String, _ verdict: FlowVerdict) -> HelperModel.Blocked {
            let facts = FlowFacts(id: UUID(), started: Date(), direction: .outgoing, transport: .tcp, remote: NetworkEndpoint(address: address, port: 443),
                                  local: nil, remoteHostname: host, app: app, via: nil, pid: 1)
            return HelperModel.Blocked(id: facts.id, facts: facts, at: facts.started, verdict: verdict)
        }
        let listed = FlowVerdict(.denied, .blocklist, entry: "ads.example.net")
        return [blocked("ads.example.net", "203.0.113.5", listed), blocked("ads.example.net", "203.0.113.5", listed),
                blocked("www.example.com", "198.51.100.7", FlowVerdict(.denied, .rule, rule: UUID())),
                blocked(nil, "192.0.2.1", FlowVerdict(.denied, .rule, rule: UUID()))]
    }

    private static func checkBlockedChoices(_ helper: HelperDelegate) {
        guard let app = helper.traffic.topApps.first?.identity else { return }
        let items = madeUpBlocked(app)
        let choices = BlockedChoices(items)
        check("a blocked app's menu offers Show Rules when a rule denied it", choices.showsRules)
        check("…Show in Blocklist for the entries that denied it", choices.entries == ["ads.example.net"], "\(choices.entries)")
        check("…Copy Domain for the domains it tried, not their addresses", choices.domains == ["example.net", "example.com"], "\(choices.domains)")
        check("…and Copy IP Address for its addresses, each once", choices.addresses == ["203.0.113.5", "198.51.100.7", "192.0.2.1"],
              "\(choices.addresses)")
        check("…and no Show Rules when only a blocklist denied it", !BlockedChoices(Array(items.prefix(2))).showsRules)
        // The sample's own: what the menu of the first blocked app holds, for the record.
        if let first = helper.model.blockedApps.first {
            let offered = BlockedChoices(first.items)
            var titles = ["Show in Monitor"]
            if offered.showsRules { titles.append("Show Rules") }
            if !offered.entries.isEmpty { titles.append("Show in Blocklist (\(offered.entries.joined(separator: ", ")))") }
            titles.append("Copy Domain (\(offered.domains.joined(separator: ", ")))")
            titles.append("Copy IP Address (\(offered.addresses.joined(separator: ", ")))")
            titles.append("Allow for 5 Minutes")
            print("HELPERCHECK MENU \(first.identity.displayName): " + titles.joined(separator: " | "))
        }
    }

    private static func checkLinks(_ helper: HelperDelegate) {
        guard let app = helper.traffic.topApps.first?.identity else { return }
        links.removeAll()
        let end = helper.traffic.chartInterval.end
        let range = DateInterval(start: end.addingTimeInterval(-60), duration: 30)
        helper.showInMonitor(range)
        let chart = links.last
        check("clicking the panel's chart opens the Monitor at the time framed, on the same five minutes",
              chart?.appDestination == .monitor && chart?.range == range && chart?.pageEnd == end, "\(String(describing: chart))")
        check("…by a link that reads back the same", chart.map { AppLink(url: $0.url) == $0 } ?? false, chart?.url.absoluteString ?? "")
        let items = madeUpBlocked(app)
        helper.showInMonitor(Array(items.prefix(2)))
        let one = links.last
        check("Show in Monitor chooses the host a blocked app tried", one?.app == app.key && one?.host == HostKey(items[0].facts).id,
              "\(String(describing: one))")
        helper.showInMonitor(items)
        check("…or the app, when it tried several", links.last?.app == app.key && links.last?.host == nil)
        helper.showRules(for: app)
        check("Show Rules opens the app's rules", links.last?.appDestination == .rules && links.last?.app == app.key)
        helper.showInBlocklist("ads.example.net")
        check("Show in Blocklist opens the blocklists at the entry", links.last?.appDestination == .blocklists && links.last?.entry == "ads.example.net")
    }

    private static func checkSoundSwitch(_ helper: HelperDelegate) {
        check("the panel shows the sound switch: a sample rule plays a sound", helper.state.rules.contains { $0.action == .playSound && $0.isEnabled })
        helper.setPlaysSounds(false)
        check("the sound switch turns sound rules off, for GuardDog's app too",
              !helper.preferences.playsSoundRules && !helper.model.preferences.playsSoundRules && !HelperPreferences.load().playsSoundRules)
        helper.setPlaysSounds(true)
        check("…and on again", helper.preferences.playsSoundRules && helper.model.preferences.playsSoundRules && HelperPreferences.load().playsSoundRules)
    }

    // MARK: Where the panel is

    /// The panel stays where it opens: dragging it doesn't take it away from the icon.
    private static func checkPanelStaysPut(_ helper: HelperDelegate) {
        check("the panel under the icon can't be dragged away from it", !helper.popoverShouldDetach(NSPopover()))
    }

    // MARK: The icon's menu

    /// A right-click on the icon: Check for Updates…, which says it's checking while it is, and says what it found.
    private static func checkIconMenu(_ helper: HelperDelegate) {
        let updates = helper.updates
        let menu = helper.makeMenu()
        check("right-clicking the icon shows Check for Updates…", menu.items.map(\.title) == ["Check for Updates…"], menu.items.map(\.title).joined(separator: ", "))
        check("…which a copy that doesn't check for updates can't choose (a sample run checks only with a feed)",
              (menu.items.first?.action != nil) == updates.checks)
        updates.beginCheckingNow()
        let busy = helper.makeMenu().items.first
        check("…and which reads Checking for Updates… while it checks", busy?.title == "Checking for Updates…" && busy?.action == nil)

        updates.checked(.upToDate, kind: .manual)
        let installed = HelperUpdates.installedVersion ?? ""
        check("Check for Updates… that finds nothing newer says GuardDog is up to date, with the version",
              updates.notice?.messageText == "GuardDog is up to date" && updates.notice?.informativeText == "You have the newest version, \(installed)."
                  && updates.notice?.window.isVisible == true && !updates.isCheckingNow,
              updates.notice.map { "\($0.messageText) / \($0.informativeText)" } ?? "nothing said")
        check("…and its menu item can be chosen again", helper.makeMenu().items.first?.title == "Check for Updates…")
        updates.dismissNotice()
        check("…OK puts it away", updates.notice == nil)

        updates.beginCheckingNow()
        updates.checked(.unanswered("offline"), kind: .manual)
        check("one GitHub doesn't answer says so", updates.notice?.messageText == "GuardDog couldn’t check for a new version"
              && updates.notice?.informativeText == "GitHub didn’t answer just now. Try again in a little while.",
              updates.notice?.messageText ?? "nothing said")
        updates.dismissNotice()

        updates.beginCheckingNow()
        updates.checked(.newer("9.9.9"), kind: .manual)
        guard let prompt = updates.prompt else {
            check("one that finds a newer version asks whether to install it", false)
            return
        }
        check("one that finds a newer version asks whether to install it, and the panel shows it",
              prompt.messageText == "GuardDog 9.9.9 is available" && updates.available == "9.9.9" && updates.notice == nil)
        updates.checked(.newer("9.9.9"), kind: .manual)
        check("…asking again while the question is open brings that question forward, rather than a second one", updates.prompt === prompt)
        updates.answerPrompt(update: false)
        updates.checked(.upToDate, kind: .startup)
        check("the panel's row goes once nothing is newer, saying nothing for a check no one asked for", updates.available == nil && updates.notice == nil)
    }

    /// The panel under the icon: on the screen as it opens, and growing down from the icon as what it shows grows (here,
    /// the row a newer version adds), its top staying where it is.
    private static func checkPanelUnderIcon(_ helper: HelperDelegate) async {
        helper.showPanel()
        // The popover settles: shown, and the same size for a moment.
        var last: NSRect?
        _ = await waitFor(5) {
            let now = helper.popoverPlacement?.window
            defer { last = now }
            return now != nil && now == last
        }
        guard let opened = helper.popoverPlacement else {
            check("the icon opens the panel under it", false)
            return
        }
        check("the panel opens under the icon, all of it on the screen",
              opened.window.maxY <= opened.screen.maxY && opened.window.minY >= opened.screen.minY, "\(opened.window) on \(opened.screen)")
        helper.updates.checked(.newer("9.9.9"), kind: .startup)
        let grew = await waitFor(5) { (helper.popoverPlacement?.window.height ?? 0) > opened.window.height + 20 }
        try? await Task.sleep(for: .milliseconds(400))
        let grown = helper.popoverPlacement?.window ?? .zero
        check("as it grows, it grows down from the icon, its top staying where it is",
              grew && abs(grown.maxY - opened.window.maxY) < 1 && grown.maxY <= opened.screen.maxY, "\(opened.window) → \(grown)")
        helper.updates.checked(.upToDate, kind: .startup)
        helper.closePanel()
        _ = await waitFor(2) { !helper.isPanelShown }
    }

    /// With the icon hidden in Settings, the panel's shortcut opens the panel in its window, just this time.
    private static func checkHiddenIcon(_ helper: HelperDelegate) async {
        var hidden = HelperPreferences.load()
        hidden.showsIcon = false
        hidden.save()
        check("Settings hides the icon", await waitFor { !helper.preferences.showsIcon })
        helper.hotKeyPressed(.panel)
        check("with the icon hidden, the panel's shortcut opens the panel in a window of its own", helper.panelWindow.isOpen)
        if let window = helper.panelWindow.window, let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            check("…which can't be moved", !window.isMovable && !window.isMovableByWindowBackground)
            check("…and sits at the top right of the screen, under the menu bar",
                  abs(window.frame.maxX - (screen.maxX - PanelWindow.margin.width)) < 1 && abs(window.frame.maxY - (screen.maxY - PanelWindow.margin.height)) < 1,
                  "\(window.frame) on \(screen)")
            check("…floating on every Space without bringing GuardDog Helper forward",
                  window.level == .floating && window.collectionBehavior.contains(.canJoinAllSpaces) && window.styleMask.contains(.nonactivatingPanel)
                      && !window.hidesOnDeactivate)
            check("…sized to the panel, with its close button", window.frame.width >= 300 && window.frame.height >= 200
                  && (window.contentViewController as? PanelHostingController)?.rootView.inWindow == true, "\(window.frame)")
            // The header is where a title bar would be: a click on the close button reaches the panel, not the title bar.
            window.contentView?.layoutSubtreeIfNeeded()
            if let content = window.contentView, let frameView = content.superview {
                let close = NSPoint(x: 20, y: frameView.bounds.height - 21)
                let hit = frameView.hitTest(close)
                check("…whose header takes clicks where a title bar would be", hit?.isDescendant(of: content) == true, String(describing: hit))
            }
        }
        helper.hotKeyPressed(.panel)
        check("…and closes it again", !helper.panelWindow.isOpen)
        var shown = HelperPreferences.load()
        shown.showsIcon = true
        shown.save()
        _ = await waitFor { helper.preferences.showsIcon }
    }

    // MARK: Shortcuts

    private static func checkShortcuts(_ helper: HelperDelegate) {
        let listening = helper.hotKeys.onPress
        helper.hotKeys.onPress = { pressed.append($0) }
        let key = HotKey(keyCode: 0x40, modifiers: [.control, .option, .shift, .command], key: "F17")
        helper.hotKeys.set([.panel: nil, .monitor: key])
        check("a shortcut set in Settings is registered with macOS", helper.hotKeys.current[.monitor] == key, "\(helper.hotKeys.current)")
        // macOS's word that it was pressed, as the hot key service sends it.
        var event: EventRef?
        CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, EventAttributes(kEventAttributeNone), &event)
        if let event {
            var id = EventHotKeyID(signature: 0x4744_686B, id: GlobalHotKeys.Action.monitor.rawValue)
            SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &id)
            SendEventToEventTarget(event, GetApplicationEventTarget())
            ReleaseEvent(event)
        }
        check("pressing it does what it's for", pressed == [.monitor], "\(pressed)")
        helper.hotKeys.set([.panel: nil, .monitor: nil])
        check("…and it's let go when it's cleared", helper.hotKeys.current.isEmpty)
        helper.hotKeys.set([.panel: HotKey(keyCode: 0x00, modifiers: [.shift], key: "A")])
        check("a shortcut that would take a plain key from every app isn't registered", helper.hotKeys.current.isEmpty)
        helper.hotKeys.onPress = listening
        helper.hotKeys.set([.panel: helper.preferences.panelHotKey, .monitor: helper.preferences.monitorHotKey])
    }

    // MARK: Updates

    /// The update check's answers, given as GitHub would give them (a sample run checks nothing by itself): the panel's
    /// row, the question a day's check asks, one at a time, and Update opening GuardDog at `guarddog://update`.
    private static func checkUpdates(_ helper: HelperDelegate) {
        let updates = helper.updates
        check("a sample run checks for updates only when given a feed", !updates.checks)
        // Where GuardDog is installed, its Info.plist gives the check the version installed and where updates come from.
        let installed = "/Applications/GuardDog.app/Contents/Info.plist"
        let info = NSDictionary(contentsOf: URL(fileURLWithPath: installed))
        check("the sandbox lets GuardDog Helper read the installed GuardDog's version and update feed",
              !FileManager.default.fileExists(atPath: installed) || (info?["CFBundleShortVersionString"] != nil && info?["PuggleUpdateURL"] != nil))
        check("the version installed is known", HelperUpdates.installedVersion != nil)
        let plain = panelHeight(helper)
        updates.checked(.newer("9.9.9"), kind: .startup)
        let withRow = panelHeight(helper)
        check("the check as GuardDog Helper starts shows a newer version at the top of the panel, and asks nothing",
              updates.available == "9.9.9" && updates.prompt == nil && withRow > plain + 20, "\(plain) → \(withRow) points high")

        updates.checked(.newer("9.9.9"), kind: .daily)
        guard let prompt = updates.prompt else {
            check("a day's check asks whether to install it", false)
            return
        }
        check("a day's check asks whether to install it, in front", prompt.messageText == "GuardDog 9.9.9 is available" && prompt.window.isVisible,
              prompt.messageText)
        check("…with Update, then Not Now", prompt.buttons.map(\.title) == ["Update", "Not Now"], prompt.buttons.map(\.title).joined(separator: ", "))
        check("…saying which version is installed, and that macOS asks for the password",
              prompt.informativeText.contains("You have GuardDog ") && prompt.informativeText.contains("password"), prompt.informativeText)
        check("…without stopping GuardDog Helper: alerts still show while it waits, and it stays in front of other apps",
              NSApp.modalWindow == nil && prompt.window.level == .floating && !prompt.window.hidesOnDeactivate)
        updates.checked(.newer("9.9.9"), kind: .daily)
        check("another day's check while it asks doesn't ask again", updates.prompt === prompt)
        updates.answerPrompt(update: false)
        check("Not Now puts the question away; the panel still shows the version",
              updates.prompt == nil && !prompt.window.isVisible && updates.available == "9.9.9")

        links.removeAll()
        updates.checked(.newer("9.9.9"), kind: .daily)
        check("the next day's check asks again", updates.prompt != nil)
        updates.answerPrompt(update: true)
        check("Update puts it away and opens GuardDog at guarddog://update",
              updates.prompt == nil && links.map(\.url.absoluteString) == ["guarddog://update"], links.map(\.url.absoluteString).joined(separator: ", "))
        links.removeAll()
        updates.install()
        check("the panel's Update… opens GuardDog at guarddog://update too", links.map(\.url.absoluteString) == ["guarddog://update"])

        updates.checked(.unanswered("offline"), kind: .daily)
        check("a check GitHub doesn't answer leaves the panel as it was, and asks nothing", updates.available == "9.9.9" && updates.prompt == nil)
        updates.checked(.newer("9.9.9"), kind: .daily)
        updates.checked(.upToDate, kind: .daily)
        check("one that finds nothing newer takes the row away, and a question still open",
              updates.available == nil && updates.prompt == nil && panelHeight(helper) == plain)
    }

    /// How high the panel is, laid out as it shows under the icon.
    private static func panelHeight(_ helper: HelperDelegate) -> CGFloat {
        NSHostingView(rootView: HelperPanelView(state: helper.state, model: helper.model, traffic: helper.traffic, helper: helper)).fittingSize.height
    }

    // MARK: The panel's width

    /// The panel keeps its width, and the same margins on both sides of its rows, whatever it shows: rates slow and
    /// fast, apps with long names blocked, every widget or none, all of it showing or too tall and scrolling, under the
    /// icon and in its window; with a trackpad's scroll bar, which floats over the rows, and with a mouse's, which macOS
    /// puts beside them. Whatever the rates, the traffic line stays on one line, so the rows below it stay put.
    private static func checkSteadyWidth(_ helper: HelperDelegate) async {
        let widgets = helper.model.preferences.panelWidgets
        let scrollHeight = HelperPanelView.scrollHeight
        // Bytes in half a second, sent and received: from hundreds of bytes a second to more than a gigabyte.
        let rates: [(sent: UInt64, received: UInt64)] = [(1_000, 1_500), (1_665, 1_665), (200_000, 20_500_000),
                                                         (532_667_000, 1_152_167_000), (761_000_000, 1_646_000_000),
                                                         (1_650_000_000, 2_000_000_000)]
        var layouts: [(name: String, layout: PanelLayout)] = []
        for mouse in [false, true] {
            useMouseScrollBars(mouse)
            let bar = mouse ? ", a mouse's scroll bar" : ""
            var heights: [String] = []
            for rate in rates {
                setRates(helper, sent: rate.sent, received: rate.received)
                let layout = panelLayout(helper)
                let shown = "↑ \(HelperTraffic.rateText(helper.traffic.rate.sent)) ↓ \(HelperTraffic.rateText(helper.traffic.rate.received))"
                layouts.append((shown + bar, layout))
                heights.append("\(shown): \(layout.height)")
            }
            let seen = Set(layouts.suffix(rates.count).map(\.layout.height))
            check("the panel's traffic line stays on one line at any rate, so the rows below it stay put" + (mouse ? ", with a mouse's scroll bar" : ""),
                  seen.count == 1 && seen.first.map { $0 > 0 } == true, heights.joined(separator: ", "))
            let blocked = longNamedBlocked(helper)
            layouts.append(("apps with long names blocked" + bar, panelLayout(helper)))
            helper.model.preferences.panelWidgets = PanelWidgetLayout(PanelWidgetKind.allCases.map { PanelWidget($0, .wide) })
            layouts.append(("every widget, wide" + bar, panelLayout(helper)))
            helper.model.preferences.panelWidgets = PanelWidgetLayout(PanelWidgetKind.allCases.map { PanelWidget($0) })
            layouts.append(("every widget, small" + bar, panelLayout(helper)))
            helper.model.preferences.panelWidgets = PanelWidgetLayout([])
            for identity in blocked { helper.model.forget(identity) }
            HelperPanelView.scrollHeight = 2_000
            layouts.append(("no widgets, all of it showing" + bar, panelLayout(helper)))
            HelperPanelView.scrollHeight = scrollHeight
            helper.model.preferences.panelWidgets = widgets
            layouts.append(("in its window" + bar, panelLayout(helper, inWindow: true)))
            // The panel itself, as the icon and the shortcut open it: measured while it shows, once it has settled (a
            // panel that's put away lays out what it shows only as it opens again).
            helper.showPanel()
            if await waitFor(3, { helper.popoverPlacement != nil }) {
                try? await Task.sleep(for: .milliseconds(400))
                if let host = shownPanel() { layouts.append(("open under the icon" + bar, layout(of: host))) }
            }
            helper.closePanel()
            _ = await waitFor(2) { !helper.isPanelShown }
            helper.panelWindow.show()
            try? await Task.sleep(for: .milliseconds(400))
            if let host = helper.panelWindow.window?.contentView { layouts.append(("open in its window" + bar, layout(of: host))) }
            helper.panelWindow.close()
        }
        useMouseScrollBars(false)
        let summary = layouts.map { "\($0.name): \($0.layout)" }.joined(separator: "; ")
        let widths = Set(layouts.map(\.layout.width))
        check("the panel keeps one width whatever it shows", widths.count == 1 && widths.first.map { $0 >= 300 } == true, summary)
        let rows = layouts.map(\.layout.rows)
        let even = rows.allSatisfy { row in row.map { abs($0.lowerBound - (layouts[0].layout.width - $0.upperBound)) < 0.5 } ?? false }
        check("…its rows keep their width and the same margin on both sides, scrolling or not, with a trackpad or a mouse",
              Set(rows).count == 1 && even, summary)
        let mode = modeSwitchFits(helper)
        check("…and its mode switch takes its row's width rather than its labels' wider one, however AppKit settles the panel",
              mode.fits, mode.detail)
    }

    /// Whether the mode switch gives way to its row's width. Its labels want a point and a half more than the rows have,
    /// and AppKit, settling the panel's layout, keeps the switch to the width SwiftUI gives it only while it holds it to
    /// that more firmly than to its labels' width; otherwise, now and then (as the panel opens, closes or changes size),
    /// the switch widens to its labels' width and every row with it. The panels shown above catch that only some of the
    /// time; this asks AppKit how firmly it holds each.
    private static func modeSwitchFits(_ helper: HelperDelegate) -> (fits: Bool, detail: String) {
        let host = NSHostingView(rootView: HelperPanelView(state: helper.state, model: helper.model, traffic: helper.traffic, helper: helper))
        host.frame.size = host.fittingSize
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        guard let control = all(host).first(where: { $0 is NSSegmentedControl }), let row = control.superview else {
            return (false, "no mode switch")
        }
        // The width SwiftUI gives the switch, and how firmly; and how firmly the switch keeps to its labels' width.
        let given = row.constraints.first { $0.identifier == "NSView-Encapsulated-Layout-Width" }?.priority ?? NSLayoutConstraint.Priority(500)
        let labels = control.contentCompressionResistancePriority(for: .horizontal)
        return (labels < given, "its labels' \(control.intrinsicContentSize.width) points held at \(labels.rawValue), "
                    + "its row's \(row.frame.width) at \(given.rawValue)")
    }

    /// The chart's times, as its five minutes slide by five seconds at a time: one on each minute that has room for it
    /// (four or five), never hanging past the chart into the panel's margins.
    private static func checkChartLabels() {
        let start = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 60).rounded(.down) * 60)
        var outside: [String] = [], counts: [String] = []
        for offset in stride(from: 0.0, to: 60, by: HelperTraffic.chartStep) {
            let interval = DateInterval(start: start.addingTimeInterval(offset), duration: 300)
            let buckets = stride(from: 0.0, to: 300, by: HelperTraffic.chartStep).map {
                ChartBucket(start: interval.start.addingTimeInterval($0), counts: HistoryCounts(sent: 40_000, received: 90_000))
            }
            // As the panel lays it out: its rows' width, between margins.
            let margin: CGFloat = 14, width: CGFloat = 312
            let host = NSHostingView(rootView: HelperPanelView.trafficChart(buckets, interval: interval, focus: nil)
                .frame(width: width).padding(.horizontal, margin).background(Color.white))
            host.frame.size = host.fittingSize
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            window.appearance = NSAppearance(named: .aqua)
            host.layoutSubtreeIfNeeded()
            let labels = timeLabels(host, below: host.bounds.height - 14)
            let name = "+\(Int(offset)) s"
            counts.append("\(name): \(labels.count)")
            if let first = labels.first, let last = labels.last, first.lowerBound < margin || last.upperBound > margin + width {
                outside.append("\(name): \(first.lowerBound)…\(last.upperBound)")
            }
        }
        check("the chart's times stay inside the panel's margins as its five minutes slide by", outside.isEmpty, outside.joined(separator: ", "))
        check("…with one on each minute that has room, rather than now four, now one",
              counts.allSatisfy { $0.hasSuffix(": 4") || $0.hasSuffix(": 5") }, counts.joined(separator: ", "))
    }

    /// Where the chart's time labels are drawn, across, from the rows below `top` (in points from the top): the runs of
    /// columns with anything drawn in them, a label to each run.
    private static func timeLabels(_ view: NSView, below top: CGFloat) -> [ClosedRange<CGFloat>] {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return [] }
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / max(1, view.bounds.width)
        let drawn = (0..<rep.pixelsWide).map { x in
            (Int(top * scale)..<rep.pixelsHigh).contains { y in
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                return color.redComponent + color.greenComponent + color.blueComponent < 2.8
            }
        }
        // Columns a few points apart belong to the same label ("3:27 PM" has spaces in it).
        var labels: [ClosedRange<CGFloat>] = []
        var run: (start: Int, end: Int)?
        for (x, ink) in drawn.enumerated() where ink {
            if let current = run, x - current.end <= Int(6 * scale) {
                run = (current.start, x)
            } else {
                if let current = run { labels.append(CGFloat(current.start) / scale...CGFloat(current.end + 1) / scale) }
                run = (x, x)
            }
        }
        if let current = run { labels.append(CGFloat(current.start) / scale...CGFloat(current.end + 1) / scale) }
        return labels
    }

    /// The panel's width, where its rows start and end across it (its mode control reaches both margins), and how tall
    /// its rows are, scrolled or not.
    private struct PanelLayout: Hashable, CustomStringConvertible {
        var width: CGFloat = 0
        var rows: ClosedRange<CGFloat>?
        var height: CGFloat = 0

        var description: String {
            "\(Int(width)) wide, rows " + (rows.map { "\($0.lowerBound)…\($0.upperBound)" } ?? "not found")
        }
    }

    /// The panel laid out as it shows under the icon (or in its window), in a window that's never shown.
    private static func panelLayout(_ helper: HelperDelegate, inWindow: Bool = false) -> PanelLayout {
        let host = NSHostingView(rootView: HelperPanelView(state: helper.state, model: helper.model, traffic: helper.traffic, helper: helper,
                                                           inWindow: inWindow))
        host.frame.size = host.fittingSize
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return layout(of: host)
    }

    private static func layout(of host: NSView) -> PanelLayout {
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let views = all(host)
        var layout = PanelLayout(width: host.bounds.width)
        if let mode = views.first(where: { $0 is NSSegmentedControl }) {
            let frame = mode.convert(mode.bounds, to: host)
            layout.rows = frame.minX...frame.maxX
        }
        if let scroll = views.first(where: { $0 is NSScrollView }) as? NSScrollView {
            layout.height = scroll.documentView?.frame.height ?? 0
        }
        return layout
    }

    /// The panel's view as it shows under the icon.
    private static func shownPanel() -> NSView? {
        NSApp.windows.first { $0.isVisible && $0.contentView is NSHostingView<HelperPanelView> }?.contentView
    }

    /// Data sent and received just now: the rates the panel shows over its chart.
    private static func setRates(_ helper: HelperDelegate, sent: UInt64, received: UInt64) {
        // Whatever came before fades away first.
        for _ in 0..<80 { helper.traffic.tick() }
        helper.traffic.apply([.traffic(FlowTraffic(id: UUID(), received: received, sent: sent, at: Date()))])
        helper.traffic.tick()
    }

    /// Apps with long names, blocked just now.
    private static func longNamedBlocked(_ helper: HelperDelegate) -> [ProcessIdentity] {
        (1...6).map { index in
            let identity = ProcessIdentity(signingID: nil, teamID: nil, signer: .developerID,
                                           path: "/Applications/An App With a Name Far Too Long for the Panel \(index).app/Contents/MacOS/App", cdhash: nil)
            let facts = FlowFacts(id: UUID(), started: Date(), direction: .outgoing, transport: .tcp,
                                  remote: NetworkEndpoint(address: "203.0.113.\(index)", port: 443), local: nil,
                                  remoteHostname: "a-very-long-host-name-\(index).tracking.example.com", app: identity, via: nil, pid: 1)
            helper.model.apply([.opened(facts, FlowVerdict(.denied, .rule, rule: UUID()))])
            return identity
        }
    }

    private static var mouseScrollBars = false

    /// Scroll bars as macOS gives them with a mouse connected (or with Show scroll bars set to Always): beside the
    /// content rather than over it. For this run only, NSScroller answers so when asked, and the app hears of it as it
    /// does when a mouse is plugged in; the person's setting isn't touched.
    private static func useMouseScrollBars(_ on: Bool) {
        guard on != mouseScrollBars,
              let preferred = class_getClassMethod(NSScroller.self, #selector(getter: NSScroller.preferredScrollerStyle)),
              let beside = class_getClassMethod(NSScroller.self, #selector(getter: NSScroller.selfCheckLegacyStyle)) else { return }
        method_exchangeImplementations(preferred, beside)
        mouseScrollBars = on
        NotificationCenter.default.post(name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
    }

    // MARK: The icon sheet

    /// The menu bar icon's styles, in black and white and in color, as the filter asks, decides silently, flashes after a
    /// denial, is off, and waits for an answer, on a window's background: for `-GDSnapshot <name> -GDSnapshotIcons YES`.
    static func iconSheet(dark: Bool) -> NSView {
        let history = sampleHistory()
        let states: [(title: String, glyph: MenuBarIcon.Glyph, flashing: Bool)] = [("Asking", .asking, false), ("Silently", .silent, false),
                                                                                  ("Denied", .silent, true), ("Off", .off, false),
                                                                                  ("Waiting", .waiting, false)]
        var rows: [IconSheet.Row] = []
        for style in HelperPreferences.IconStyle.allCases {
            for inColor in style.showsTraffic ? [false, true] : [false] {
                let icons = states.map { state in
                    IconSheet.Icon(image: MenuBarIcon.image(glyph: state.glyph, description: state.title, style: style, inColor: inColor,
                                                           flashing: state.flashing, sent: 23_400, received: 1_480_000, history: history),
                                   flashing: state.flashing)
                }
                rows.append(IconSheet.Row(title: style.title + (style.showsTraffic ? (inColor ? ", in color" : ", black and white") : ""), icons: icons))
            }
        }
        let host = NSHostingView(rootView: IconSheet(rows: rows, states: states.map(\.title)))
        host.frame.size = host.fittingSize
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        if dark {
            window.appearance = NSAppearance(named: .darkAqua)
            host.appearance = NSAppearance(named: .darkAqua)
        }
        host.layoutSubtreeIfNeeded()
        return host
    }
}

extension NSScroller {
    /// What `preferredScrollerStyle` says with a mouse connected: swapped in by the self-check.
    @objc fileprivate class var selfCheckLegacyStyle: NSScroller.Style { .legacy }
}

/// The icon sheet's grid: a row for each style, a column for each state.
private struct IconSheet: View {
    struct Icon {
        let image: NSImage
        let flashing: Bool
    }

    struct Row: Identifiable {
        let id = UUID()
        let title: String
        let icons: [Icon]
    }

    let rows: [Row]
    let states: [String]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
            GridRow {
                Text("")
                ForEach(states, id: \.self) { Text($0).font(.gd(10.5, .semibold)).foregroundStyle(Theme.textSecondary) }
            }
            ForEach(rows) { row in
                GridRow {
                    Text(row.title).font(.gd(11.5)).foregroundStyle(Theme.textPrimary)
                    ForEach(row.icons.indices, id: \.self) { index in
                        let icon = row.icons[index]
                        // A template is colored as the menu bar colors it: black or white, red while it flashes.
                        Image(nsImage: icon.image)
                            .renderingMode(icon.image.isTemplate ? .template : .original)
                            .foregroundStyle(icon.flashing ? Color(nsColor: .systemRed) : Theme.textPrimary)
                            .frame(height: 22)
                    }
                }
            }
        }
        .padding(14)
        .background(Theme.canvas)
    }
}
#endif
