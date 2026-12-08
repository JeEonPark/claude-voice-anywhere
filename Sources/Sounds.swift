import AppKit

/// Feedback sounds: a few tiny tones synthesized in code plus the built-in
/// macOS alert sounds in /System/Library/Sounds. Nothing is downloaded.
enum SoundCatalog {
    struct Option: Hashable, Identifiable {
        let id: String
        let label: String
    }

    private struct Tone {
        let startHz: Double
        let endHz: Double
        let duration: Double
        /// Exponential decay time constant in seconds.
        let decay: Double
        let amplitude: Double
    }

    private static let tones: [String: (label: String, tone: Tone)] = [
        "synth.tick": ("Tick (short, high)", Tone(startHz: 2300, endHz: 2100, duration: 0.06, decay: 0.018, amplitude: 0.55)),
        "synth.tock": ("Tock (short, low)", Tone(startHz: 1150, endHz: 720, duration: 0.07, decay: 0.022, amplitude: 0.6)),
        "synth.blip": ("Blip (soft)", Tone(startHz: 1320, endHz: 1320, duration: 0.11, decay: 0.045, amplitude: 0.45)),
    ]

    private static let systemDirectory = "/System/Library/Sounds"

    static var options: [Option] {
        let synthesized = ["synth.tick", "synth.tock", "synth.blip"].compactMap { id in
            tones[id].map { Option(id: id, label: $0.label) }
        }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: systemDirectory)) ?? []
        let system = files.filter { $0.hasSuffix(".aiff") }.sorted().map { file -> Option in
            let name = String(file.dropLast(".aiff".count))
            return Option(id: "system.\(name)", label: "\(name) (system)")
        }
        return synthesized + system
    }

    static func label(for id: String) -> String {
        options.first { $0.id == id }?.label ?? id
    }

    /// Creates a fresh NSSound for the given id, or nil if unknown.
    static func makeSound(_ id: String) -> NSSound? {
        if let entry = tones[id] {
            return NSSound(data: wavData(for: entry.tone))
        }
        if id.hasPrefix("system.") {
            let name = String(id.dropFirst("system.".count))
            guard !name.contains("/") else { return nil }
            return NSSound(contentsOfFile: "\(systemDirectory)/\(name).aiff", byReference: true)
        }
        return nil
    }

    /// Renders a short sine "blip" (optionally sweeping in pitch) as a 16-bit
    /// mono WAV file in memory.
    private static func wavData(for tone: Tone) -> Data {
        let sampleRate = 44_100.0
        let count = Int(tone.duration * sampleRate)
        let attack = 0.003
        var samples = [Int16](repeating: 0, count: count)
        var phase = 0.0
        for i in 0..<count {
            let t = Double(i) / sampleRate
            let progress = Double(i) / Double(max(count - 1, 1))
            let frequency = tone.startHz + (tone.endHz - tone.startHz) * progress
            phase += 2 * .pi * frequency / sampleRate
            let envelope = min(t / attack, 1) * exp(-t / tone.decay)
            // A little second harmonic makes it sound like a click, not a beep.
            let value = (sin(phase) + 0.18 * sin(2 * phase)) / 1.18
            samples[i] = Int16(max(-1, min(1, value * envelope * tone.amplitude)) * Double(Int16.max))
        }

        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let byteCount = UInt32(count * 2)
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36) + byteCount)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        append(UInt32(16))  // fmt chunk size
        append(UInt16(1))  // PCM
        append(UInt16(1))  // mono
        append(UInt32(sampleRate))
        append(UInt32(sampleRate) * 2)  // byte rate
        append(UInt16(2))  // block align
        append(UInt16(16))  // bits per sample
        data.append(contentsOf: Array("data".utf8))
        append(byteCount)
        for sample in samples { append(sample) }
        return data
    }
}

/// Plays feedback sounds on the main thread, keeping each NSSound alive until
/// it has finished.
final class SoundPlayer {
    static let shared = SoundPlayer()

    private var playing: [NSSound] = []

    func play(_ id: String, volume: Double) {
        guard let sound = SoundCatalog.makeSound(id) else { return }
        sound.volume = Float(min(max(volume, 0), 1))
        playing.removeAll { !$0.isPlaying }
        playing.append(sound)
        sound.play()
    }
}
