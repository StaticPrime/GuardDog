#if DEBUG
import AppKit
import GuardDogKit

/// The self-test's checks of where GuardDog keeps the choices made in its Settings window: in the defaults it shares with
/// GuardDog Helper and the `guarddog` command, read over once from where an earlier version kept them, and read again
/// when `guarddog settings` changes them.
extension SelfTest {
    static func checkPreferences(_ app: AppModel) async {
        checkPreferencesShared()
        checkPreferencesReadOver()
        await checkPreferencesFromCommand(app)
    }

    /// Two defaults of the self-test's own, the shared ones and GuardDog's own, emptied after.
    private static func withDefaults(_ body: (_ shared: UserDefaults, _ own: UserDefaults) -> Void) {
        let names = ["GuardDog Shared \(UUID().uuidString)", "GuardDog Own \(UUID().uuidString)"]
        guard let shared = UserDefaults(suiteName: names[0]), let own = UserDefaults(suiteName: names[1]) else { return }
        body(shared, own)
        for name in names { shared.removePersistentDomain(forName: name) }
    }

    /// What `guarddog settings` writes is what GuardDog reads, and a choice made in Settings is kept where it reads it.
    private static func checkPreferencesShared() {
        withDefaults { shared, own in
            var written = AppPreferences()
            written.mapStyle = .satellite
            written.rateUnit = .bits
            shared.set(try? JSONEncoder().encode(written), forKey: AppPreferences.key)
            shared.set(false, forKey: AppPreferences.automaticUpdatesKey)
            let settings = AppSettings(defaults: own, sharedDefaults: shared)
            check("the choices made in Settings are read from the defaults GuardDog shares with GuardDog Helper and guarddog",
                  settings.mapStyle == .satellite && settings.rateUnit == .bits && !settings.automaticUpdates)
            settings.meterStyle = .total
            settings.automaticUpdates = true
            let kept = AppPreferences.load(from: shared)
            check("…and a choice made is kept there, Automatic Updates beside them, none in GuardDog’s own",
                  kept.meterStyle == .total && kept.mapStyle == .satellite && AppPreferences.automaticUpdates(in: shared)
                      && own.object(forKey: "MonitorMeterStyle") == nil && own.object(forKey: AppPreferences.automaticUpdatesKey) == nil)
        }
    }

    /// The choices an earlier GuardDog kept in its own defaults are read over once.
    private static func checkPreferencesReadOver() {
        withDefaults { shared, own in
            own.set("bits", forKey: "MonitorRateUnit")
            own.set(false, forKey: "MonitorShowsLocalNetwork")
            own.set([8.54, 47.37], forKey: "MonitorMyLocation")
            own.set(false, forKey: AppPreferences.automaticUpdatesKey)
            let settings = AppSettings(defaults: own, sharedDefaults: shared)
            check("the choices an earlier GuardDog kept in its own defaults are read over",
                  settings.rateUnit == .bits && !settings.showsLocalNetwork && settings.myLocation == [8.54, 47.37] && !settings.automaticUpdates)
            own.set("bytes", forKey: "MonitorRateUnit")
            own.set(true, forKey: AppPreferences.automaticUpdatesKey)
            let next = AppSettings(defaults: own, sharedDefaults: shared)
            check("…once: after that they’re read where GuardDog Helper and guarddog reach them", next.rateUnit == .bits && !next.automaticUpdates)
        }
    }

    /// `guarddog settings set`, run as the command runs it, against the sample's preferences: GuardDog reads the change
    /// as it's announced, and the Monitor's filter bar follows the local network's, as Settings ▸ Monitor's switch does.
    private static func checkPreferencesFromCommand(_ app: AppModel) async {
        let settings = app.settings
        let saved = (preferences: settings.preferences, automaticUpdates: settings.automaticUpdates, local: app.monitor.showsLocalNetwork)
        let console = SelfTestConsole()
        let channel = SelfTestChannel()
        let environment = ToolEnvironment(console: console, connect: { channel }, preferences: DefaultsPreferences(DebugLaunchOptions.sampleDefaults),
                                          installedApps: { [] })
        let status = await GuardDogTool.run(["settings", "set", "monitor.rateUnit", "bits", "monitor.showsLocalNetwork", "off",
                                             "general.automaticUpdates", "off"], environment: environment)
        check("guarddog settings set changes GuardDog’s own choices, once an administrator says yes, as guarddog asks before every change",
              status == 0 && channel.administratorAsked == 1, "\(channel.administratorAsked) asked. \(console.text)")
        check("…and GuardDog reads them as they’re announced, the Monitor’s filter bar following", await waitFor {
            settings.rateUnit == .bits && !settings.showsLocalNetwork && !settings.automaticUpdates && !app.monitor.showsLocalNetwork
        }, "\(settings.rateUnit), local network \(settings.showsLocalNetwork), updates \(settings.automaticUpdates)")
        let refused = await GuardDogTool.run(["settings", "set", "general.helperAtLogin", "off"], environment: environment)
        check("…but GuardDog Helper opening at login is no longer a setting: it always runs",
              refused != 0 && SettingsTable.item("general.helperAtLogin") == nil && !SettingsTable.items.contains { $0.readOnlyReason != nil },
              console.text)
        settings.preferences = saved.preferences
        settings.automaticUpdates = saved.automaticUpdates
        app.monitor.showsLocalNetwork = saved.local
    }
}

/// What a command run by the self-test writes.
nonisolated private final class SelfTestConsole: ToolConsole, @unchecked Sendable {
    private let lock = NSLock()
    private var written = ""
    let outputIsTerminal = false
    let inputIsTerminal = false
    let errorIsTerminal = false
    let columns = 100

    var text: String { lock.withLock { written } }

    func write(_ text: String, toError: Bool) { lock.withLock { written += text } }
    func write(_ data: Data) {}
    func readLine() -> String? { nil }
    func readInput() -> Data { Data() }
}

/// A sample filter of its own, reached as `guarddog` reaches the real one and answering it as the command line, for the
/// commands the self-test runs. A stand-in administrator says yes when asked, and is counted.
nonisolated private final class SelfTestChannel: FilterChannel, @unchecked Sendable {
    private let lock = NSLock()
    private let filter = SampleFilter(presenter: nil)
    private var asked = 0
    let events = AsyncStream<[FilterEvent]> { $0.finish() }

    init() {
        _ = filter.start()
    }

    var administratorAsked: Int { lock.withLock { asked } }

    func call(_ request: FilterRequest) async throws -> FilterResponse {
        lock.withLock { filter.answer(request, userID: getuid(), role: .commandLine) }
    }

    func asAdministrator<Result: Sendable>(right: String, prompt: String,
                                           _ body: @concurrent @Sendable (Data) async throws -> Result) async throws -> Result {
        lock.withLock { asked += 1 }
        return try await body(Data("administrator".utf8))
    }
}
#endif
