import AVFoundation
import CoreHaptics
import UIKit

// The interface's taps and sounds, as Settings allows. A game or a test session in front gets none, but for Quick
// Access's tap. The sounds play in the audio session Pinguin's AudioOut sets for the games (playback, mixed with other
// apps'), set the same way from launch: they follow the volume buttons and the silent switch leaves them on, as games.
enum Feedback {
    enum Cue: Equatable {
        // Focus moved.
        case move
        // A choice, or a page or menu opening.
        case select
        case back
        // A weightier choice: install, sign in or out, close a game, quit.
        case confirm
        case launch
        case panel(open: Bool)
        case toggle(on: Bool)
    }

    static let soundsKey = "interfaceSounds"
    static let hapticsKey = "haptics"
    // The input router sets it as a game or a test session comes in front or goes.
    static var sessionShown = false

    static var soundsOn: Bool {
        get { UserDefaults.standard.object(forKey: soundsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: soundsKey) }
    }

    static var hapticsOn: Bool {
        get { UserDefaults.standard.object(forKey: hapticsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: hapticsKey) }
    }

    private enum Sound: String, CaseIterable {
        case tick = "Tick", select = "Select", back = "Back", panel = "Panel", toggle = "Toggle"
    }

    private static var sounds: [Sound: AVAudioPlayer] = [:]
    static let level: Float = 0.5
    private static let selection = UISelectionFeedbackGenerator()
    private static var impacts: [UIImpactFeedbackGenerator.FeedbackStyle: UIImpactFeedbackGenerator] = [:]
    private static var lastMove: TimeInterval = 0

    // Loads the sounds and wakes the Taptic Engine, so the first tick comes on time.
    static func prepare() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, options: .mixWithOthers)
        try? session.setActive(true)
        for sound in Sound.allCases where sounds[sound] == nil {
            guard let url = Bundle.main.url(forResource: sound.rawValue, withExtension: "caf"),
                  let player = try? AVAudioPlayer(contentsOf: url) else { continue }
            player.volume = level
            player.prepareToPlay()
            sounds[sound] = player
        }
        selection.prepare()
    }

    static func play(_ cue: Cue) {
        // Holding a direction repeats faster than a tick can be heard apart.
        if cue == .move {
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastMove > 0.04 else { return }
            lastMove = now
        }
        if !sessionShown || cue == .panel(open: true) || cue == .panel(open: false) { tap(cue) }
        guard soundsOn, !sessionShown, let player = sounds[sound(cue)] else { return }
        player.currentTime = 0
        player.play()
    }

    static func tap(_ cue: Cue) {
        guard hapticsOn else { return }
        switch cue {
        case .move:
            selection.selectionChanged()
            selection.prepare()
        case .select: impact(.light, 0.9)
        case .back: impact(.soft, 0.75)
        case .confirm: impact(.medium, 1)
        case .launch: impact(.heavy, 1)
        case .panel(let open): impact(open ? .rigid : .soft, open ? 0.8 : 0.9)
        case .toggle(let on): impact(.rigid, on ? 0.6 : 0.35)
        }
    }

    private static func sound(_ cue: Cue) -> Sound {
        switch cue {
        case .move: return .tick
        case .select, .confirm, .launch: return .select
        case .back, .panel(open: false): return .back
        case .panel(open: true): return .panel
        case .toggle: return .toggle
        }
    }

    private static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle, _ intensity: CGFloat) {
        let generator = impacts[style] ?? UIImpactFeedbackGenerator(style: style)
        impacts[style] = generator
        generator.impactOccurred(intensity: intensity)
        generator.prepare()
    }
}

// The startup's sound and taps as one Core Haptics pattern, so the taps land on the sound's hit. The pattern goes to
// the haptic server with its start time before the code memory is asked for, as the animation goes to the render
// server: the debugger stops this whole process while it authorises the code memory, during the startup. Without
// haptics hardware there is no Core Haptics and the sound plays from this process. HomeState's end of the startup cuts
// both, so a skip leaves nothing playing over the home.
enum StartupFeedback {
    private static var engine: CHHapticEngine?
    private static var player: CHHapticPatternPlayer?
    private static var sound: AVAudioPlayer?
    // What plays the sound and the taps, and how they were started, for MetalDeck.log.
    private(set) static var route: String?

    // Haptics are on but Core Haptics can't play the pattern.
    static var needsFallbackTap: Bool { Feedback.hapticsOn && player == nil }

    static func prepare() {
        guard engine == nil, sound == nil else { return }
        let url = Feedback.soundsOn ? Bundle.main.url(forResource: "Startup", withExtension: "caf") : nil
        guard url != nil || Feedback.hapticsOn else { return }
        var refusal = "no haptics hardware"
        if CHHapticEngine.capabilitiesForHardware().supportsHaptics {
            do {
                // The shared session, so the sound follows the volume buttons and the silent switch as the others do.
                let engine = try CHHapticEngine(audioSession: AVAudioSession.sharedInstance())
                // Without its default fade in and out.
                let resource = try url.map {
                    try engine.registerAudioResource($0, options: [CHHapticAudioResourceKeyUseVolumeEnvelope: false])
                }
                try engine.start()
                player = try engine.makePlayer(with: pattern(sound: resource))
                self.engine = engine
                route = [url == nil ? nil : "the sound", Feedback.hapticsOn ? "the taps" : nil].compactMap { $0 }
                    .joined(separator: " and ") + " in a Core Haptics pattern"
                return
            } catch {
                player = nil
                refusal = "\(error)"
            }
        }
        route = [url == nil ? nil : "the sound from AVAudioPlayer", Feedback.hapticsOn ? "a tap from UIKit" : nil]
            .compactMap { $0 }.joined(separator: " and ") + ", without Core Haptics: \(refusal)"
        guard let url else { return }
        sound = try? AVAudioPlayer(contentsOf: url)
        sound?.volume = Feedback.level
        sound?.prepareToPlay()
    }

    // `time` is the sound's start in media time, BootFrame.soundHit before the ignition.
    static func start(at time: CFTimeInterval) {
        let delay = time - CACurrentMediaTime()
        if delay < 0 { note("set \(Int(-delay * 1000)) ms late") }
        if let sound { sound.play(atTime: sound.deviceCurrentTime + max(delay, 0)) }
        guard let engine, let player else { return }
        do {
            try player.start(atTime: engine.currentTime + max(delay, 0))
        } catch {
            note("its start failed: \(error)")
        }
    }

    private static func note(_ text: String) {
        route = route.map { "\($0), \(text)" } ?? text
    }

    static func stop() {
        sound?.stop()
        sound = nil
        try? player?.stop(atTime: CHHapticTimeImmediate)
        engine?.stop(completionHandler: nil)
        player = nil
        engine = nil
    }

    // From the sound's start: a click as the line powers on, a rumble rising while the ball charges, a gap while the
    // halves snap shut, the hit with a falling rumble, and a tick on the glint.
    private static func pattern(sound: CHHapticAudioResourceID?) throws -> CHHapticPattern {
        let audio = sound.map {
            [CHHapticEvent(audioResourceID: $0, parameters: [
                CHHapticEventParameter(parameterID: .audioVolume, value: Feedback.level),
            ], relativeTime: 0)]
        } ?? []
        guard Feedback.hapticsOn else { return try CHHapticPattern(events: audio, parameterCurves: []) }
        let zero = BootFrame.ignition - BootFrame.soundHit
        let hit = BootFrame.soundHit, charge = 0.32 - zero, snap = 0.93 - zero
        let events = [
            event(.hapticTransient, at: 0, intensity: 0.35, sharpness: 0.9),
            event(.hapticContinuous, at: charge, duration: snap - charge, intensity: 0.55, sharpness: 0.25),
            event(.hapticTransient, at: hit, intensity: 1, sharpness: 0.7),
            event(.hapticContinuous, at: hit, duration: 0.4, intensity: 0.8, sharpness: 0.15),
            event(.hapticTransient, at: 2.12 - zero, intensity: 0.28, sharpness: 1),
        ]
        let swell = CHHapticParameterCurve(parameterID: .hapticIntensityControl, controlPoints: [
            CHHapticParameterCurve.ControlPoint(relativeTime: charge, value: 0.2),
            CHHapticParameterCurve.ControlPoint(relativeTime: snap - 0.05, value: 1),
            CHHapticParameterCurve.ControlPoint(relativeTime: hit, value: 1),
            CHHapticParameterCurve.ControlPoint(relativeTime: hit + 0.4, value: 0),
            CHHapticParameterCurve.ControlPoint(relativeTime: hit + 0.42, value: 1),
        ], relativeTime: 0)
        return try CHHapticPattern(events: audio + events, parameterCurves: [swell])
    }

    private static func event(_ type: CHHapticEvent.EventType, at time: TimeInterval, duration: TimeInterval = 0,
                              intensity: Float, sharpness: Float) -> CHHapticEvent {
        CHHapticEvent(eventType: type, parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
        ], relativeTime: time, duration: duration)
    }
}
