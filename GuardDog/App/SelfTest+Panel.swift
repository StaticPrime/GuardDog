#if DEBUG
import AppKit
import GuardDogKit

/// The self-test's checks of what GuardDog Helper's panel and Settings ▸ Menu Bar need from the app: the `guarddog://`
/// links the panel opens (a time, an app, a host, an app's rules, a blocklist entry), the map's place from Location
/// Services, the helper's preferences as older versions saved them, and the shortcut recorder.
extension SelfTest {
    static func checkPanel(_ delegate: AppDelegate, _ app: AppModel, _ controller: MainWindowController) async {
        await checkLinks(delegate, app)
        await checkServicesLocation(app)
        checkHelperPreferences()
        checkShortcutRecorder()
    }

    // MARK: Links

    private static func open(_ link: AppLink, _ delegate: AppDelegate) {
        delegate.application(NSApp, open: [link.url])
    }

    private static func checkLinks(_ delegate: AppDelegate, _ app: AppModel) async {
        let monitor = app.monitor
        let step = ChartPage.fiveMinutes.step
        let end = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / step).rounded(.up) * step)
        let framed = DateInterval(start: end.addingTimeInterval(-60), duration: 30)
        monitor.sidebar = .rules(.all)
        open(AppLink(destination: "monitor", range: framed, pageEnd: end), delegate)
        check("a link from the panel’s chart opens the Monitor at the time framed, on five minutes that end now",
              await waitFor { monitor.chosenRange == framed && monitor.page == .fiveMinutes && monitor.pageEnd == nil && monitor.sidebar == .allConnections },
              "\(String(describing: monitor.chosenRange)), \(monitor.page), \(String(describing: monitor.pageEnd))")
        let earlier = end.addingTimeInterval(-3_600)
        let past = DateInterval(start: earlier.addingTimeInterval(-120), duration: 50)
        open(AppLink(destination: "monitor", range: past, pageEnd: earlier), delegate)
        check("…and an earlier time on the page it was on", await waitFor { monitor.chosenRange == past && monitor.pageEnd == earlier })
        monitor.jumpToNow()

        // An app the panel lists as blocked, and one of its hosts.
        let listed = await waitFor(10) { !monitor.hosts.isEmpty }
        if listed, let host = monitor.hosts.first(where: { monitor.node(for: .host(app: $0.app, host: $0.id)) != nil }) {
            open(AppLink(destination: "monitor", app: host.app, host: host.id), delegate)
            check("Show in Monitor from the panel chooses the host under its app", await waitFor { monitor.selection == .host(app: host.app, host: host.id) },
                  "\(String(describing: monitor.selection))")
            open(AppLink(destination: "monitor", app: host.app), delegate)
            check("…or the app", await waitFor { monitor.selection == .app(host.app) })
        } else {
            check("the Monitor lists hosts to choose from a link", false)
        }
        monitor.selection = nil

        open(AppLink(destination: "rules", app: SampleTraffic.mail.key), delegate)
        check("Show Rules from the panel narrows the Rules list to the app’s rules",
              await waitFor { monitor.ruleFocus?.key == SampleTraffic.mail.key && monitor.sidebar.listsRules })
        monitor.ruleFocus = nil

        open(AppLink(destination: "blocklists", entry: "ads.example.net"), delegate)
        check("Show in Blocklist from the panel opens the list that has the entry, searched for it", await waitFor {
            if case .blocklist = monitor.sidebar { return monitor.search == "ads.example.net" }
            return false
        }, "\(monitor.sidebar), “\(monitor.search)”")
        monitor.search = ""

        monitor.sidebar = .allConnections
        delegate.application(NSApp, open: [URL(string: "guarddog://nowhere?app=x")!, URL(string: "https://example.com/monitor")!])
        try? await Task.sleep(for: .milliseconds(300))
        check("a link to nowhere GuardDog knows changes nothing", monitor.sidebar == .allConnections && monitor.selection == nil)
    }

    // MARK: Location Services

    private static func checkServicesLocation(_ app: AppModel) async {
        let settings = app.settings
        let chosen = settings.myLocation
        settings.myLocation = nil
        settings.helper.usesLocationServices = true
        guard let zurich = CoarseLocation(longitude: 8.54, latitude: 47.37) else { return }
        ServicesLocation.save(.located(zurich))
        check("where GuardDog Helper says Location Services puts the Mac reaches the app", await waitFor { settings.servicesLocation == .located(zurich) })
        check("…and starts the map’s lines, rounded to a tenth of a degree", settings.mapLocation == [8.5, 47.4], "\(String(describing: settings.mapLocation))")
        settings.myLocation = [2.35, 48.86]
        check("choosing a place on the map turns Use Location Services off", !settings.helper.usesLocationServices && settings.mapLocation == [2.35, 48.86])
        check("…and forgets the place Location Services gave", await waitFor { ServicesLocation.load() == .waiting && settings.servicesLocation == .waiting })
        settings.helper.usesLocationServices = true
        ServicesLocation.save(.notAllowed)
        check("while Location Services isn’t allowed, the place chosen still starts the lines",
              await waitFor { settings.servicesLocation == .notAllowed } && settings.mapLocation == [2.35, 48.86])
        settings.helper.usesLocationServices = false
        check("turning Use Location Services off forgets what it said", await waitFor { ServicesLocation.load() == .waiting })
        settings.myLocation = chosen
        settings.helper.usesLocationServices = false
    }

    // MARK: Preferences

    private static func checkHelperPreferences() {
        func decode(_ json: String) -> HelperPreferences? { try? JSONDecoder().decode(HelperPreferences.self, from: Data(json.utf8)) }
        let old = decode(#"{"showsIcon":true,"iconStyle":"glyphAndMeter","flashesOnDeny":false}"#)
        check("the icon with rates, as GuardDog saved it before, still reads as Shield and Rates",
              old?.iconStyle == .glyphAndRates && old?.flashesOnDeny == false && old?.panelRates == .automatic && old?.panelHotKey == nil)
        let unknown = decode(#"{"iconStyle":"sparkles","panelRates":"sometimes","usesLocationServices":true}"#)
        check("an icon style or rates choice GuardDog doesn’t know falls back to its default, keeping the rest",
              unknown?.iconStyle == .glyph && unknown?.panelRates == .automatic && unknown?.usesLocationServices == true)
        var preferences = HelperPreferences()
        preferences.iconStyle = .glyphAndChart
        preferences.iconInColor = true
        preferences.panelRates = .never
        preferences.panelHotKey = HotKey(keyCode: 0x05, modifiers: [.option, .command], key: "G")
        let saved = (try? JSONEncoder().encode(preferences)).flatMap { try? JSONDecoder().decode(HelperPreferences.self, from: $0) }
        check("the icon, the panel’s rates and the shortcuts are kept as chosen", saved == preferences)
        check("Automatic shows the rates only while data flows", !HelperPreferences.PanelRates.automatic.shows(sent: 0, received: 0)
              && HelperPreferences.PanelRates.automatic.shows(sent: 0, received: 512) && HelperPreferences.PanelRates.always.shows(sent: 0, received: 0)
              && !HelperPreferences.PanelRates.never.shows(sent: 9_000, received: 9_000))
    }

    // MARK: The shortcut recorder

    private static func checkShortcutRecorder() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 220, height: 40), styleMask: [.titled], backing: .buffered, defer: true)
        // Swift keeps the window: closing it mustn't release it too, or it's freed while AppKit still lists it.
        window.isReleasedWhenClosed = false
        let recorder = ShortcutRecorderView(frame: NSRect(x: 10, y: 9, width: 160, height: 22))
        recorder.name = "Show the Monitor"
        var recorded: [HotKey?] = []
        recorder.onChange = { recorded.append($0) }
        window.contentView?.addSubview(recorder)
        func press(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags, _ characters: String) -> NSEvent? {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                             characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)
        }
        func click() {
            let point = recorder.convert(NSPoint(x: 40, y: 11), to: nil)
            if let event = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                              context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                recorder.mouseDown(with: event)
            }
        }
        check("the shortcut box isn’t where a window starts with the keyboard", !recorder.canBecomeKeyView || NSApp.isFullKeyboardAccessEnabled)
        window.makeFirstResponder(recorder)
        check("…and having the keyboard doesn’t start recording", !recorder.isRecording)
        click()
        check("clicking the shortcut box starts recording", recorder.isRecording && recorder.text == "Type Shortcut")
        if let event = press(0x05, [.option, .command], "g") { _ = recorder.performKeyEquivalent(with: event) }
        check("pressing ⌥⌘G records ⌥⌘G and stops recording", recorded.last == HotKey(keyCode: 0x05, modifiers: [.option, .command], key: "G")
              && !recorder.isRecording, "\(recorded)")
        recorder.shortcut = recorded.last ?? nil
        check("the box shows the shortcut, and tells VoiceOver what it is",
              recorder.text == "⌥⌘G" && recorder.accessibilityValue() as? String == "Option-Command-G" && recorder.accessibilityLabel() == "Shortcut to show the Monitor",
              "\(recorder.text), \(String(describing: recorder.accessibilityValue()))")
        click()
        if let event = press(HotKey.escapeKeyCode, [], "\u{1B}") { recorder.keyDown(with: event) }
        check("Esc stops recording and keeps the shortcut", !recorder.isRecording && recorded.count == 1)
        click()
        if let event = press(0x33, [], "\u{7F}") { recorder.keyDown(with: event) }
        check("Delete clears the shortcut", recorded.count == 2 && recorded.last == .some(nil) && !recorder.isRecording)
        window.close()
    }
}
#endif
