import Foundation

/// Ufolio's arrival sound, "Warp Bloom", made from scratch (no sound file): a soft, airy rise
/// that blooms into a wide, shimmering chord and rings out, three seconds in all. Quiet, and the
/// same every time.
enum ArrivalSound {
    static let rate = 44_100.0
    static let duration = 3.0

    /// Left and right samples, between -1 and 1.
    static func samples() -> (left: [Float], right: [Float]) {
        let count = Int(rate * duration)
        var left = [Float](repeating: 0, count: count)
        var right = [Float](repeating: 0, count: count)
        var noise = Noise()
        var leftAir = Filter(), rightAir = Filter()
        // C, G, C, E, G and a D on top: a major chord with a ninth, open and bright.
        let chord = [130.8, 196.0, 261.6, 329.6, 392.0, 587.3]
        let detune = [1.0, 1.0035, 0.9965]   // three voices a note, a hair apart, for width
        var phases = [Double](repeating: 0, count: chord.count * detune.count)

        for i in 0..<count {
            let t = Double(i) / rate
            var l = 0.0, r = 0.0

            // 1. The rise: airy noise through a filter sweeping up, swelling in.
            if t < 0.85 {
                let p = t / 0.85
                let cutoff = 300 + 6_000 * p * p
                l += leftAir.band(noise.next(), cutoff: cutoff) * 0.12 * p * p
                r += rightAir.band(noise.next(), cutoff: cutoff * 1.05) * 0.12 * p * p
            }

            // 2. The bloom: the chord opens just before the rise peaks, bright at first, then pure.
            if t > 0.7 {
                let u = t - 0.7
                let envelope = smoothstep(u / 0.25) * exp(-u * 0.9)
                let brightness = 0.6 * exp(-u * 3)
                for (n, frequency) in chord.enumerated() {
                    for (v, amount) in detune.enumerated() {
                        let k = n * detune.count + v
                        phases[k] += 2 * .pi * frequency * amount / rate
                        let s = sin(phases[k] + brightness * sin(2 * phases[k])) * 0.05 * envelope
                        switch v {
                        case 1: l += s
                        case 2: r += s
                        default: l += s * 0.5; r += s * 0.5
                        }
                    }
                }
            }
            left[i] = Float(l); right[i] = Float(r)
        }

        // 3. Space: a soft reverb of its own to ring out in, then a gentle fade to silence.
        let wetLeft = Reverb.process(left, seed: 0), wetRight = Reverb.process(right, seed: 1)
        var peak: Float = 0
        for i in 0..<count {
            let fade = Float(min(1, Double(count - 1 - i) / (rate * 0.4)))
            left[i] = (left[i] * 0.85 + wetLeft[i] * 0.45) * fade
            right[i] = (right[i] * 0.85 + wetRight[i] * 0.45) * fade
            peak = max(peak, abs(left[i]), abs(right[i]))
        }
        // The same level every time, with any peak rounded off rather than clipped.
        let gain = peak > 0 ? 0.51 / peak : 0
        for i in 0..<count {
            left[i] = softClip(left[i] * gain)
            right[i] = softClip(right[i] * gain)
        }
        return (left, right)
    }

    private static func smoothstep(_ x: Double) -> Double {
        let c = max(0, min(1, x))
        return c * c * (3 - 2 * c)
    }

    private static func softClip(_ x: Float) -> Float { tanh(x * 1.2) / tanh(1.2) }

    /// The same noise every time, so the sound never changes.
    private struct Noise {
        var state: UInt32 = 0x2468_ACE1
        mutating func next() -> Double {
            state ^= state << 13; state ^= state >> 17; state ^= state << 5
            return Double(state) / Double(UInt32.max) * 2 - 1
        }
    }

    /// A gentle resonant filter (state-variable); its band-pass is the rise's air.
    private struct Filter {
        private var low = 0.0, bandpass = 0.0
        mutating func band(_ input: Double, cutoff: Double) -> Double {
            let f = 2 * sin(.pi * min(cutoff, 9_000) / ArrivalSound.rate)
            low += f * bandpass
            let high = input - low - 0.3 * bandpass
            bandpass += f * high
            return bandpass
        }
    }

    /// A small Schroeder reverb: four combs in parallel, then two all-passes. A roomy size, with a
    /// tail that darkens as it fades.
    private enum Reverb {
        static func process(_ input: [Float], seed: Int) -> [Float] {
            let spread = seed * 23   // the right side a touch different, for width
            var out = [Float](repeating: 0, count: input.count)
            for base in [1557, 1617, 1491, 1422] {
                let delay = Int(Double(base + spread) * 1.5)
                var buffer = [Float](repeating: 0, count: delay)
                var index = 0, filtered: Float = 0
                for i in 0..<input.count {
                    let y = buffer[index]
                    filtered = y * 0.6 + filtered * 0.4
                    buffer[index] = input[i] + filtered * 0.8
                    out[i] += y * 0.25
                    index = (index + 1) % delay
                }
            }
            for base in [556, 441] {
                let delay = Int(Double(base + spread) * 1.5)
                var buffer = [Float](repeating: 0, count: delay)
                var index = 0
                for i in 0..<out.count {
                    let y = buffer[index]
                    buffer[index] = out[i] + y * 0.5
                    out[i] = y - out[i] * 0.5
                    index = (index + 1) % delay
                }
            }
            return out
        }
    }
}
