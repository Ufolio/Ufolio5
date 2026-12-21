import AVFoundation

/// Plays the arrival sound (see Core/ArrivalSound.swift) once Ufolio has opened, and from
/// Settings › Appearance's Play button. Everything audio happens on its own queue: starting an
/// audio engine takes the Mac a moment, which on the main thread held up the first window.
enum ArrivalSoundPlayer {
    private static let queue = DispatchQueue(label: "ufolio.arrivalsound", qos: .userInitiated)
    nonisolated(unsafe) private static var engine: AVAudioEngine?   // only touched on `queue`
    nonisolated(unsafe) private static var buffer: AVAudioPCMBuffer?   // made once, on `queue`

    /// As Ufolio opens, if it's switched on (Settings › Appearance).
    static func playAtLaunch() {
        guard Prefs.bool(Prefs.arrivalSound), TestHooks.value("UFOLIO_SILENT") == nil else { return }
        play()
    }

    static func play() {
        queue.async {
            guard let buffer = buffer ?? makeBuffer() else { return }
            self.buffer = buffer
            let engine = AVAudioEngine()
            // No sound output to play to (none connected, or a Mac without one): nothing is played. Wired to an output of
            // no channels, the audio engine stops the whole app (it raises an exception nothing can catch), at launch.
            let output = engine.outputNode.outputFormat(forBus: 0)
            guard output.sampleRate > 0, output.channelCount > 0 else { return }
            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: buffer.format)
            engine.mainMixerNode.outputVolume = 0.55
            do { try engine.start() } catch { return }
            self.engine?.stop()   // one at a time: Play pressed again starts it over
            self.engine = engine
            player.scheduleBuffer(buffer) {
                // Let the engine go once it's done; only this play's (a newer one may be running).
                queue.asyncAfter(deadline: .now() + 0.3) {
                    engine.stop()
                    if self.engine === engine { self.engine = nil }
                }
            }
            player.play()
        }
    }

    private static func makeBuffer() -> AVAudioPCMBuffer? {
        let (left, right) = ArrivalSound.samples()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: ArrivalSound.rate, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(left.count)),
              let channels = buffer.floatChannelData else { return nil }
        buffer.frameLength = buffer.frameCapacity
        left.withUnsafeBufferPointer { channels[0].update(from: $0.baseAddress!, count: left.count) }
        right.withUnsafeBufferPointer { channels[1].update(from: $0.baseAddress!, count: right.count) }
        return buffer
    }
}
