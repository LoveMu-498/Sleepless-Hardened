import AppKit

// Only direct interaction handlers request these cues. State refresh, timers,
// notifications and the lid alarm have independent lifetimes.
enum InteractionCue: Hashable {
    case end
    case mode(WakeMode)

    func file(in resources: URL) -> URL {
        switch self {
        case .end: return resources.appendingPathComponent("Sounds/End.wav")
        case .mode(let mode):
            return URL(fileURLWithPath: "/System/Library/Sounds/\(mode.systemSound).aiff")
        }
    }

    var volume: Float {
        switch self {
        case .end: 0.40
        case .mode(let mode): mode.soundVolume
        }
    }
}

@MainActor
final class InteractionSounds: ObservableObject {
    static let shared = InteractionSounds()
    private static let key = "interactionSoundsEnabled"
    private let defaults: UserDefaults
    private var cache: [InteractionCue: NSSound] = [:]
    private var playing: NSSound?
    @Published private(set) var enabled: Bool

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.object(forKey: Self.key) as? Bool ?? true
    }

    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        defaults.set(value, forKey: Self.key)
        enabled = value
        if !value { playing?.stop() }
    }

    @discardableResult
    func play(_ cue: InteractionCue) -> Bool {
        guard enabled, let resources = Bundle.main.resourceURL else { return false }
        let url = cue.file(in: resources)
        guard let sound = cache[cue] ?? NSSound(contentsOf: url, byReference: true) else {
            EventLog.shared.record("sound.missing", ["file": url.lastPathComponent])
            return false
        }
        cache[cue] = sound
        playing?.stop()
        playing = sound
        sound.currentTime = 0
        sound.volume = cue.volume
        let accepted = sound.play()
        if !accepted { EventLog.shared.record("sound.failed", ["file": url.lastPathComponent]) }
        return accepted
    }
}
