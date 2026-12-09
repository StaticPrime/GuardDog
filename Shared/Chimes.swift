import AppKit
import GuardDogKit

/// Plays sound rules' sounds, and previews them: GuardDog's own tones (made once, then kept) and macOS's alert sounds.
/// A busy rule can't make a din: at most a few sounds play at once, and a few start each second.
@MainActor
final class Chimes: NSObject, NSSoundDelegate {
    static let shared = Chimes()

    /// How loud, from 0 to 1 (Settings ▸ Notifications).
    var volume: Float = 0.7
    /// Counts sounds without making them: self-tests and snapshots run quietly.
    var isSilent = false

    static let mostPerSecond = 8
    static let mostAtOnce = 6

    /// Tones already made, by id and level.
    private var made: [String: Data] = [:]
    private var playing: [ObjectIdentifier: NSSound] = [:]
    private var started: [Date] = []
    /// How many sounds have started: the self-test's count.
    private(set) var startedCount = 0

    /// Plays a sound once, as the editor and Settings do when someone asks to hear it: a tone that follows traffic plays
    /// as it does for a busy connection.
    func preview(_ sound: RuleSound, volume: Float? = nil) {
        play(sound, level: sound.followsTraffic ? 4 : 0, volume: volume, limited: false)
    }

    /// Plays a sound for a connection; nothing when too many are playing, or have just started.
    func play(_ sound: RuleSound, level: Int = 0, volume: Float? = nil, limited: Bool = true) {
        if limited {
            let now = Date()
            started.removeAll { now.timeIntervalSince($0) > 1 }
            guard started.count < Self.mostPerSecond, playing.count < Self.mostAtOnce else { return }
            started.append(now)
        }
        guard let player = player(for: sound, level: level) else { return }
        if isSilent {
            startedCount += 1
            return
        }
        player.volume = volume ?? self.volume
        player.delegate = self
        let key = ObjectIdentifier(player)
        playing[key] = player
        startedCount += 1
        if !player.play() { playing[key] = nil }
    }

    /// Stops every sound playing, as turning sounds off does.
    func stopAll() {
        for sound in playing.values { sound.stop() }
        playing = [:]
    }

    private func player(for sound: RuleSound, level: Int) -> NSSound? {
        if let name = sound.systemName {
            // A copy, so the same sound can play over itself.
            return NSSound(named: NSSound.Name(name))?.copy() as? NSSound
        }
        let key = "\(sound.id)#\(level)"
        if let data = made[key] { return NSSound(data: data) }
        guard let data = ToneSynth.wav(sound.id, level: level) else { return nil }
        made[key] = data
        return NSSound(data: data)
    }

    nonisolated func sound(_ sound: NSSound, didFinishPlaying flag: Bool) {
        let key = ObjectIdentifier(sound)
        Task { @MainActor in self.playing[key] = nil }
    }
}

/// Follows the connections a sound rule with a tone that follows traffic covered: each time one reports traffic, its
/// tone plays again, at the level for the data it moved since. A connection is followed until it closes, for a few
/// minutes at most, and only a few dozen at once.
@MainActor
final class TrafficChimes {
    private struct Followed {
        var sound: RuleSound
        var received: UInt64 = 0
        var sent: UInt64 = 0
        var since: Date
    }

    static let longest: TimeInterval = 5 * 60
    static let mostFollowed = 32

    private var followed: [UUID: Followed] = [:]
    let chimes: Chimes

    init(chimes: Chimes = .shared) {
        self.chimes = chimes
    }

    var count: Int { followed.count }

    /// A sound rule covered a connection: its sound plays now, and again with its traffic when the sound follows it.
    func cue(_ sound: RuleSound, for connection: UUID, allowed: Bool, now: Date = Date()) {
        chimes.play(sound)
        guard sound.followsTraffic, allowed else { return }
        if followed.count >= Self.mostFollowed {
            followed = followed.filter { now.timeIntervalSince($0.value.since) < Self.longest }
            guard followed.count < Self.mostFollowed else { return }
        }
        followed[connection] = Followed(sound: sound, since: now)
    }

    func apply(_ events: [FilterEvent], now: Date = Date()) {
        guard !followed.isEmpty else { return }
        for event in events {
            switch event {
            case let .traffic(traffic):
                guard var connection = followed[traffic.id] else { continue }
                if now.timeIntervalSince(connection.since) > Self.longest {
                    followed[traffic.id] = nil
                    continue
                }
                let moved = traffic.received.subtractingClamped(connection.received) + traffic.sent.subtractingClamped(connection.sent)
                connection.received = traffic.received
                connection.sent = traffic.sent
                followed[traffic.id] = connection
                if moved > 0 { chimes.play(connection.sound, level: ToneSynth.level(bytes: moved)) }
            case let .closed(traffic):
                followed[traffic.id] = nil
            default:
                continue
            }
        }
    }

    func stopAll() {
        followed = [:]
        chimes.stopAll()
    }
}

private extension UInt64 {
    func subtractingClamped(_ other: UInt64) -> UInt64 { self > other ? self - other : 0 }
}
