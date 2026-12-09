import Foundation

/// GuardDog's own sounds (`RuleSound.tones`), made from numbers when they're first needed and written out as WAV audio,
/// so there are no sound files to ship. Tones that follow traffic come in `levels` versions, from a trickle of data to
/// a flood: higher, louder or busier as more data moves.
public enum ToneSynth {
    public static let sampleRate = 44_100

    /// How many versions a tone that follows traffic has.
    public static let levels = 8

    /// The version for an amount of data moved since the last report: one step up for every four times as much, from
    /// 4 KB (level 0 below it) to 16 MB and more (level 7).
    public static func level(bytes: UInt64) -> Int {
        var level = 0
        var limit: UInt64 = 4 * 1024
        while bytes >= limit, level < levels - 1 {
            level += 1
            limit *= 4
        }
        return level
    }

    /// The tone's samples, from -1 to 1, at `sampleRate`; nil for an id that isn't one of GuardDog's tones.
    public static func samples(_ id: String, level: Int = 0) -> [Float]? {
        let level = min(max(level, 0), levels - 1)
        let made: [Float]
        switch id {
        case "woof": made = woof()
        case "bell": made = bell()
        case "blip": made = blip()
        case "pluck": made = pluck()
        case "knock": made = knock()
        case "chirp": made = chirp()
        case "drip": made = drip(level)
        case "ticker": made = ticker(level)
        case "swell": made = swell(level)
        default: return nil
        }
        return faded(made)
    }

    /// The tone as a WAV file: 16-bit mono PCM.
    public static func wav(_ id: String, level: Int = 0) -> Data? {
        samples(id, level: level).map(wav(samples:))
    }

    public static func wav(samples: [Float]) -> Data {
        var data = Data()
        data.reserveCapacity(44 + samples.count * 2)
        func append<Value: FixedWidthInteger>(_ value: Value) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let byteCount = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8))
        append(36 + byteCount)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        append(UInt32(16))                  // the format chunk's size
        append(UInt16(1))                   // PCM
        append(UInt16(1))                   // one channel
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * 2))      // bytes a second
        append(UInt16(2))                   // bytes a frame
        append(UInt16(16))                  // bits a sample
        data.append(contentsOf: Array("data".utf8))
        append(byteCount)
        for sample in samples {
            append(Int16((min(max(sample, -1), 1) * 32_767).rounded()))
        }
        return data
    }

    // MARK: The tones

    /// A soft, short bark: a falling voice with a breath at its start.
    private static func woof() -> [Float] {
        let length = 0.24
        var out = silence(length)
        var phase = 0.0
        var noise = Noise(seed: 7)
        var smooth: Float = 0
        for index in out.indices {
            let time = seconds(index)
            let fall = pow(1 - time / length, 2)
            phase += 2 * .pi * (140 + 190 * fall) / Double(sampleRate)
            var voice = 0.0
            for harmonic in 1...7 {
                let weight = (harmonic == 2 ? 1.5 : 1) / Double(harmonic * harmonic)
                voice += sin(phase * Double(harmonic)) * weight
            }
            let breath = Double(noise.next()) * 0.3 * exp(-time * 45)
            let envelope = min(1, time / 0.012) * exp(-time * 13)
            // A little smoothing takes the edge off the harmonics, as a throat would.
            smooth += 0.35 * (Float((voice + breath) * envelope) - smooth)
            out[index] = smooth
        }
        return normalized(out, peak: 0.85)
    }

    /// A small bell: partials that don't line up as an instrument's do, each dying away at its own pace.
    private static func bell() -> [Float] {
        let partials: [(ratio: Double, amplitude: Double, decay: Double)] = [
            (1, 1, 3.2), (2, 0.55, 4.5), (2.76, 0.4, 6), (5.4, 0.22, 9), (8.93, 0.12, 13),
        ]
        var out = silence(1.3)
        for index in out.indices {
            let time = seconds(index)
            var value = 0.0
            for partial in partials {
                value += partial.amplitude * sin(2 * .pi * 880 * partial.ratio * time) * exp(-time * partial.decay)
            }
            out[index] = Float(value * min(1, time / 0.002))
        }
        return normalized(out, peak: 0.6)
    }

    /// A quick, bright blip that rises a little.
    private static func blip() -> [Float] {
        let length = 0.08
        var out = silence(length)
        var phase = 0.0
        for index in out.indices {
            let time = seconds(index)
            phase += 2 * .pi * (1_200 + 300 * time / length) / Double(sampleRate)
            let envelope = min(1, time / 0.003) * exp(-time * 30)
            out[index] = Float(sin(phase) * envelope)
        }
        return normalized(out, peak: 0.6)
    }

    /// A plucked string: a burst of noise that a delay line smooths into a note (the Karplus–Strong way).
    private static func pluck() -> [Float] {
        var out = silence(0.8)
        let period = Int(Double(sampleRate) / 392)
        var noise = Noise(seed: 11)
        var line = (0..<period).map { _ in noise.next() }
        var position = 0
        for index in out.indices {
            let next = (position + 1) % period
            out[index] = line[position]
            line[position] = 0.996 * 0.5 * (line[position] + line[next])
            position = next
        }
        return normalized(out, peak: 0.7)
    }

    /// Two knocks on wood.
    private static func knock() -> [Float] {
        var out = silence(0.32)
        var noise = Noise(seed: 3)
        for start in [0.0, 0.13] {
            let first = Int(start * Double(sampleRate))
            var phase = 0.0
            for offset in 0..<Int(0.12 * Double(sampleRate)) where first + offset < out.count {
                let time = seconds(offset)
                phase += 2 * .pi * (120 + 90 * exp(-time * 60)) / Double(sampleRate)
                let body = sin(phase) * exp(-time * 45)
                let click = Double(noise.next()) * exp(-time * 900)
                out[first + offset] += Float(body + 0.5 * click)
            }
        }
        return normalized(out, peak: 0.8)
    }

    /// Two rising chirps, like a small bird's.
    private static func chirp() -> [Float] {
        var out = silence(0.2)
        for start in [0.0, 0.1] {
            let first = Int(start * Double(sampleRate))
            let length = 0.07
            var phase = 0.0
            for offset in 0..<Int(length * Double(sampleRate)) where first + offset < out.count {
                let progress = seconds(offset) / length
                phase += 2 * .pi * (2_000 + 1_800 * progress * progress) / Double(sampleRate)
                out[first + offset] += Float(sin(phase) * sin(.pi * progress))
            }
        }
        return normalized(out, peak: 0.45)
    }

    /// A drop of water, higher and louder the more data moved.
    private static func drip(_ level: Int) -> [Float] {
        let base = 520 * pow(2, Double(level) / 4)
        var out = silence(0.2)
        var phase = 0.0
        for index in out.indices {
            let time = seconds(index)
            phase += 2 * .pi * base * (1 + 1.6 * (1 - exp(-time * 55))) / Double(sampleRate)
            let envelope = min(1, time / 0.002) * exp(-time * 24)
            out[index] = Float(sin(phase) * envelope)
        }
        return normalized(out, peak: louder(0.4, level))
    }

    /// A counter's ticks over about a second: one for a trickle, more the more data moved.
    private static func ticker(_ level: Int) -> [Float] {
        var out = silence(1)
        var noise = Noise(seed: UInt32(17 + level))
        let ticks = 1 + level * 2
        for tick in 0..<ticks {
            // Spread out, but not evenly: a counter's ticks come as they come.
            let slot = 0.9 / Double(ticks)
            let start = Double(tick) * slot + Double(noise.next() + 1) / 2 * slot * 0.6
            let first = Int(start * Double(sampleRate))
            var last: Float = 0
            for offset in 0..<Int(0.006 * Double(sampleRate)) where first + offset < out.count {
                let sample = noise.next()
                // The difference of two noise samples: a click with its low end taken out.
                out[first + offset] += (sample - last) * Float(exp(-seconds(offset) * 700))
                last = sample
            }
        }
        return normalized(out, peak: 0.55)
    }

    /// A soft swell that climbs a five-note scale as more data moves.
    private static func swell(_ level: Int) -> [Float] {
        let steps = [0, 2, 4, 7, 9, 12, 14, 16]
        let frequency = 330 * pow(2, Double(steps[level]) / 12)
        let length = 0.7
        var out = silence(length)
        for index in out.indices {
            let time = seconds(index)
            let tone = sin(2 * .pi * frequency * time) + 0.3 * sin(4 * .pi * frequency * time)
            let rise = min(1, time / 0.14)
            let fall = time < 0.14 ? 1 : 0.5 * (1 + cos(.pi * (time - 0.14) / (length - 0.14)))
            out[index] = Float(tone * rise * rise * fall)
        }
        return normalized(out, peak: louder(0.35, level))
    }

    // MARK: Helpers

    private static func silence(_ seconds: Double) -> [Float] {
        [Float](repeating: 0, count: Int(seconds * Double(sampleRate)))
    }

    private static func seconds(_ index: Int) -> Double { Double(index) / Double(sampleRate) }

    /// The loudest sample brought to `peak`.
    private static func normalized(_ samples: [Float], peak: Float) -> [Float] {
        let loudest = samples.reduce(0) { max($0, abs($1)) }
        guard loudest > 0 else { return samples }
        return samples.map { $0 / loudest * peak }
    }

    /// A peak that grows with the level, up to half again as loud.
    private static func louder(_ peak: Float, _ level: Int) -> Float {
        peak * (1 + 0.5 * Float(level) / Float(levels - 1))
    }

    /// The last few milliseconds faded out, so no tone ends with a click.
    private static func faded(_ samples: [Float]) -> [Float] {
        var samples = samples
        let fade = min(samples.count, sampleRate / 200)
        for step in 0..<fade {
            samples[samples.count - 1 - step] *= Float(step) / Float(fade)
        }
        return samples
    }

    /// The same noise every time, so a tone always sounds the same.
    private struct Noise {
        var state: UInt32

        init(seed: UInt32) { state = seed }

        mutating func next() -> Float {
            state = state &* 1_664_525 &+ 1_013_904_223
            return Float(state >> 8) / Float(1 << 24) * 2 - 1
        }
    }
}
