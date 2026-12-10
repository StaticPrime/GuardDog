import Foundation
import Testing
@testable import GuardDogKit

/// GuardDog Helper's menu bar icon and panel: the links that open GuardDog's app, the keyboard shortcuts, the focus frame,
/// the icon's chart and meter, and the rough place from Location Services.
struct HelperSupportTests {
    // MARK: Links

    @Test("the menu bar icon starts as the shield alone, with no traffic beside it, until it's changed: catches a busier default")
    func iconStartsPlain() throws {
        #expect(HelperPreferences().iconStyle == .glyph && !HelperPreferences().iconStyle.showsTraffic)
        let saved = try JSONDecoder().decode(HelperPreferences.self, from: Data(#"{"showsIcon":true}"#.utf8))
        #expect(saved.iconStyle == .glyph)
        let chosen = try JSONDecoder().decode(HelperPreferences.self, from: Data(#"{"iconStyle":"glyphAndMeter"}"#.utf8))
        #expect(chosen.iconStyle == .glyphAndRates)
    }

    @Test("a link with a time, an app, a host and an entry reads back the same: catches a time or a name lost on the way to the app")
    func linkRoundTrip() throws {
        let range = DateInterval(start: Date(timeIntervalSince1970: 1_765_280_000), end: Date(timeIntervalSince1970: 1_765_280_010))
        let link = AppLink(destination: "Monitor", range: range, pageEnd: Date(timeIntervalSince1970: 1_765_280_100),
                           app: "path:/usr/bin/a b+c&d=e#f", host: "apple:com.apple.Safari|outgoing|www.example.com", entry: "ads.example.net")
        let read = try #require(AppLink(url: link.url))
        #expect(read == link)
        #expect(read.destination == "monitor", "the destination is read in lower case, as the app's are")
        #expect(link.url.absoluteString.hasPrefix("guarddog://monitor?"))
    }

    @Test("a plain link has no details, and only guarddog links are read: catches another app's link opening the Monitor")
    func plainLink() throws {
        let link = try #require(AppLink(url: URL(string: "guarddog://rules")!))
        #expect(link == AppLink(destination: "rules"))
        #expect(AppLink(destination: "rules").url == URL(string: "guarddog://rules"))
        #expect(AppLink(url: URL(string: "https://example.com/monitor")!) == nil)
        #expect(AppLink(url: URL(string: "guarddog:")!) == nil)
    }

    @Test("a time that ends before it starts, isn't a number or is longer than the history is left out: catches a link that shows nothing")
    func badRanges() throws {
        let backwards = try #require(AppLink(url: URL(string: "guarddog://monitor?from=1765280010&to=1765280000")!))
        #expect(backwards.range == nil)
        let words = try #require(AppLink(url: URL(string: "guarddog://monitor?from=soon&to=later&end=never")!))
        #expect(words.range == nil && words.pageEnd == nil)
        let decade = try #require(AppLink(url: URL(string: "guarddog://monitor?from=1000000000&to=1765280000")!))
        #expect(decade.range == nil)
        let empty = try #require(AppLink(url: URL(string: "guarddog://monitor?app=&host=")!))
        #expect(empty.app == nil && empty.host == nil)
    }

    @Test("a name too long to be GuardDog's own is left out of a link: catches any web page filling the Monitor's search")
    func overlongValues() throws {
        let long = String(repeating: "a", count: 5_000)
        let link = try #require(AppLink(url: AppLink(destination: "blocklists", app: "path:/Applications/Mail.app", entry: long).url))
        #expect(link.entry == nil && link.app == "path:/Applications/Mail.app")
    }

    // MARK: Keyboard shortcuts

    @Test("a shortcut is written in macOS's order and spoken in words: catches ⌘⌥ where the menus say ⌥⌘")
    func shortcutTitles() {
        let all = HotKey(keyCode: 0x05, modifiers: [.command, .shift, .option, .control], key: "g")
        #expect(all.title == "⌃⌥⇧⌘G")
        #expect(all.spokenTitle == "Control-Option-Shift-Command-G")
        #expect(HotKey(keyCode: 0x31, modifiers: [.option, .command], key: " ").title == "⌥⌘Space")
        #expect(HotKey(keyCode: 0x7E, modifiers: [.control, .option], key: "").spokenTitle == "Control-Option-Up Arrow")
        #expect(HotKey(keyCode: 0x60, modifiers: [], key: "").title == "F5")
    }

    @Test("a shortcut needs two modifier keys, or a function key, and none of macOS's own: catches ⌘C or ⇧⌘3 taken from every app")
    func shortcutValidity() {
        #expect(HotKey(keyCode: 0x05, modifiers: [.option, .command], key: "g").isValid)
        #expect(HotKey(keyCode: 0x05, modifiers: [.control, .shift], key: "g").isValid)
        #expect(HotKey(keyCode: 0x60, modifiers: [], key: "").isValid, "a function key works by itself")
        #expect(!HotKey(keyCode: 0x08, modifiers: [.command], key: "c").isValid, "one modifier would take ⌘C from every app")
        #expect(!HotKey(keyCode: 0x05, modifiers: [.shift], key: "g").isValid)
        #expect(!HotKey(keyCode: 0x05, modifiers: [], key: "g").isValid)
        #expect(!HotKey(keyCode: 0x14, modifiers: [.shift, .command], key: "3").isValid, "⇧⌘3 takes a screenshot")
        #expect(!HotKey(keyCode: 0x35, modifiers: [.option, .command], key: "").isValid, "⌥⌘⎋ is Force Quit")
        #expect(!HotKey(keyCode: 0x0C, modifiers: [.control, .command], key: "q").isValid, "⌃⌘Q locks the screen")
    }

    @Test("a shortcut's modifiers reach macOS as Carbon's flags, and survive saving: catches ⌥ registered as ⌃")
    func shortcutFlags() throws {
        let key = HotKey(keyCode: 0x05, modifiers: [.command, .option], key: "G")
        #expect(key.carbonModifiers == (1 << 8) | (1 << 11))
        #expect(HotKey(keyCode: 0x05, modifiers: [.control, .shift], key: "G").carbonModifiers == (1 << 12) | (1 << 9))
        let read = try JSONDecoder().decode(HotKey.self, from: JSONEncoder().encode(key))
        #expect(read == key)
    }

    // MARK: The focus frame

    @Test("the focus frame covers 10, 30, 50 seconds or the whole chart by the keys held: catches ⌘ and ⌥ swapped")
    func focusDurations() {
        #expect(FocusFrame.duration(command: false, option: false, whole: 300) == 10)
        #expect(FocusFrame.duration(command: true, option: false, whole: 300) == 30)
        #expect(FocusFrame.duration(command: false, option: true, whole: 300) == 50)
        #expect(FocusFrame.duration(command: true, option: true, whole: 300) == 300)
    }

    @Test("the focus frame sits on whole bars around the pointer and stays inside the chart: catches a frame hanging off either end")
    func focusInterval() {
        let start = Date(timeIntervalSince1970: 1_765_280_000)
        let chart = DateInterval(start: start, duration: 300)
        let middle = FocusFrame.interval(around: start.addingTimeInterval(123), duration: 10, step: 5, within: chart)
        #expect(middle == DateInterval(start: start.addingTimeInterval(120), duration: 10))
        let left = FocusFrame.interval(around: start.addingTimeInterval(2), duration: 50, step: 5, within: chart)
        #expect(left == DateInterval(start: start, duration: 50))
        let right = FocusFrame.interval(around: start.addingTimeInterval(299), duration: 30, step: 5, within: chart)
        #expect(right == DateInterval(start: start.addingTimeInterval(270), duration: 30))
        let whole = FocusFrame.interval(around: start.addingTimeInterval(40), duration: 300, step: 5, within: chart)
        #expect(whole == chart)
        let tooLong = FocusFrame.interval(around: start.addingTimeInterval(40), duration: 900, step: 5, within: chart)
        #expect(tooLong == chart)
    }

    // MARK: The icon

    @Test("the icon's chart keeps five minutes, five seconds a bar, averaging each second's rate: catches a chart that grows without end")
    func rateHistory() {
        var history = RateHistory()
        let start = Date(timeIntervalSince1970: 1_765_280_000)
        for second in 0..<5 { history.add(sent: 100, received: Double(second) * 100, at: start.addingTimeInterval(Double(second))) }
        history.add(sent: 0, received: 0, at: start.addingTimeInterval(5))
        #expect(history.rates.first == RateHistory.Rate(sent: 100, received: 200))
        for second in 6..<1_000 { history.add(sent: 50, received: 50, at: start.addingTimeInterval(Double(second))) }
        #expect(history.rates.count == RateHistory.count)
        #expect(history.peak == 1_024, "a trickle stays low on the chart")
    }

    @Test("time the Mac slept shows as no traffic, and the history seeds the chart as GuardDog Helper starts: catches old bars drawn as now")
    func rateHistoryGapsAndSeed() {
        var history = RateHistory()
        let start = Date(timeIntervalSince1970: 1_765_280_000)
        history.add(sent: 5_000, received: 5_000, at: start)
        history.add(sent: 10, received: 10, at: start.addingTimeInterval(60))
        let rates = history.rates
        #expect(rates.count == 13 && rates[0].sent == 5_000 && rates[1...11].allSatisfy { $0.sent == 0 })

        var seeded = RateHistory()
        let now = start.addingTimeInterval(302)
        let buckets = (0..<61).map { ChartBucket(start: start.addingTimeInterval(Double($0) * 5), counts: HistoryCounts(sent: 5_000, received: 10_000)) }
        seeded.seed(buckets, step: 5, now: now)
        #expect(seeded.rates.count == RateHistory.count)
        #expect(seeded.rates.dropLast().allSatisfy { $0 == RateHistory.Rate(sent: 1_000, received: 2_000) })
        #expect(seeded.peak == 2_000)
    }

    @Test("the meter fills a sixth for each tenfold, empty below 100 bytes a second: catches a meter full at every rate")
    func meter() {
        #expect(RateMeter.fraction(0) == 0 && RateMeter.fraction(100) == 0 && RateMeter.fraction(.nan) == 0)
        #expect(abs(RateMeter.fraction(1_000) - 1.0 / 6) < 0.000_1)
        #expect(abs(RateMeter.fraction(1_000_000) - 4.0 / 6) < 0.000_1)
        #expect(RateMeter.fraction(1e12) == 1)
    }

    // MARK: My location

    @Test("Location Services' place is kept to a tenth of a degree: catches a street-level place handed to the app")
    func coarseLocation() throws {
        let place = try #require(CoarseLocation(longitude: 8.541_694, latitude: 47.376_887))
        #expect(place.pair == [8.5, 47.4])
        #expect(CoarseLocation(longitude: -0.04, latitude: 51.48)?.pair == [0, 51.5], "no minus zero")
        #expect(CoarseLocation(longitude: 181, latitude: 0) == nil && CoarseLocation(longitude: .nan, latitude: 0) == nil)
        #expect(CoarseLocation([8.5]) == nil && CoarseLocation([8.54, 47.37])?.pair == [8.5, 47.4])
    }
}
