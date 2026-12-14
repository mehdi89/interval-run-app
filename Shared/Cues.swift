import AVFoundation
import Foundation
import ObjectiveC

#if os(iOS)
import UIKit
#elseif os(watchOS)
import WatchKit
#endif

private extension CueKind {
    var manifestKey: String {
        switch self {
        case .countdown: return "countdown"
        case .warning: return "warning"
        case .startHard: return "startHard"
        case .startRecovery: return "startRecovery"
        case .startWarmup: return "startWarmup"
        case .pause: return "pause"
        case .resume: return "resume"
        case .complete: return "complete"
        }
    }
}

private struct AudioManifest: Decodable {
    let sfx: [String: String]
    let phrases: [String: String]
}

private struct AudioCatalog {
    static let subdirectory = "Audio"

    let sfx: [String: String]
    let phrases: [String: String]
    private let bundle: Bundle

    init(bundle: Bundle = .main) {
        self.bundle = bundle
        guard let url = bundle.url(forResource: "manifest", withExtension: "json", subdirectory: Self.subdirectory),
              let data = try? Data(contentsOf: url),
              let manifest = try? JSONDecoder().decode(AudioManifest.self, from: data)
        else {
            self.sfx = [:]
            self.phrases = [:]
            return
        }
        self.sfx = manifest.sfx
        self.phrases = manifest.phrases
    }

    func sfxURL(for kind: CueKind) -> URL? {
        guard let stem = sfx[kind.manifestKey] else { return nil }
        return fileURL(forStem: stem)
    }

    func resolveVoiceURLs(for rawMessage: String) -> [URL]? {
        let normalized = Self.normalize(rawMessage)
        guard !normalized.isEmpty else { return nil }

        if let stem = phrases[normalized], let url = fileURL(forStem: stem) {
            return [url]
        }

        // Compose natural two-part announcements such as "Round 1 of 4. Run hard for 4 minutes"
        // or "Last round. Run hard for 1000 meters" without ever mixing voice engines.
        if let separator = normalized.range(of: ". ") {
            let prefix = String(normalized[..<separator.lowerBound])
            let remainder = String(normalized[separator.upperBound...])
            if let prefixStem = phrases[prefix],
               let remainderStem = phrases[remainder],
               let prefixURL = fileURL(forStem: prefixStem),
               let remainderURL = fileURL(forStem: remainderStem)
            {
                return [prefixURL, remainderURL]
            }
        }

        return nil
    }

    private func fileURL(forStem stem: String) -> URL? {
        bundle.url(forResource: stem, withExtension: "m4a", subdirectory: Self.subdirectory)
    }

    static func normalize(_ text: String) -> String {
        var normalized = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        while normalized.hasSuffix(".") {
            normalized.removeLast()
            normalized = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return normalized
    }
}

@MainActor
final class Cues: NSObject, CuePlaying, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    private nonisolated(unsafe) static var cueIDAssociationKey: UInt8 = 0
    private static let catalog = AudioCatalog()

    private enum PlaybackItem {
        case file(URL)
        case fallbackTone(Data)
    }

    private let speech = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?

    private var activeCueID = 0
    private var awaitingPlayer = false
    private var awaitingSpeech = false
    private var pendingItems: [PlaybackItem] = []
    private var fallbackSpeechMessage: String?
    private var itemFallbackTask: Task<Void, Never>?
    private var cadenceTask: Task<Void, Never>?
    private var safetyTask: Task<Void, Never>?
    private var deactivationTask: Task<Void, Never>?

    #if os(iOS)
    private let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private let heavyImpact = UIImpactFeedbackGenerator(style: .heavy)
    private let softImpact = UIImpactFeedbackGenerator(style: .soft)
    private let rigidImpact = UIImpactFeedbackGenerator(style: .rigid)
    private let notificationFeedback = UINotificationFeedbackGenerator()
    #endif

    // Defensive fallback only used if bundled ElevenLabs SFX files are unavailable.
    private static let fallbackToneLibrary: [CueKind: Data] = [
        .countdown: makeFallbackToneWAV([(880, 0.100)]),
        .warning: makeFallbackToneWAV([(988, 0.080), (0, 0.055), (988, 0.080)]),
        .startHard: makeFallbackToneWAV([(660, 0.110), (0, 0.025), (990, 0.110)]),
        .startRecovery: makeFallbackToneWAV([(784, 0.110), (0, 0.025), (523, 0.110)]),
        .startWarmup: makeFallbackToneWAV([(587, 0.160)]),
        .pause: makeFallbackToneWAV([(440, 0.120)]),
        .resume: makeFallbackToneWAV([(523, 0.090), (0, 0.025), (659, 0.090)]),
        .complete: makeFallbackToneWAV([(523, 0.110), (0, 0.025), (659, 0.110), (0, 0.025), (784, 0.110)])
    ]

    override init() {
        super.init()
        speech.delegate = self
    }

    // MARK: - Bundled Asset Inspection (Used by Tests)

    static func resolvedSFXURL(for kind: CueKind) -> URL? {
        catalog.sfxURL(for: kind)
    }

    static func resolvedVoiceURLs(for message: String) -> [URL]? {
        catalog.resolveVoiceURLs(for: message)
    }

    static var bundledPhraseCount: Int {
        catalog.phrases.count
    }

    // MARK: - CuePlaying

    func stop() {
        activeCueID += 1
        let cueID = activeCueID
        cancelPendingTasks()
        clearAudioState()
        stopActivePlayback()
        deactivateSession(for: cueID, afterStopSpeaking: true)
    }

    func play(_ message: String, kind: CueKind, voice: Bool, tones: Bool, haptics: Bool) {
        if haptics {
            triggerHaptic(for: kind)
        }

        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldSpeak = voice && !trimmed.isEmpty
        guard shouldSpeak || tones else { return }

        activeCueID += 1
        let cueID = activeCueID

        cancelPendingTasks()
        clearAudioState()
        stopActivePlayback()

        let session = AVAudioSession.sharedInstance()
        if shouldSpeak {
            try? session.setCategory(
                .playback,
                mode: .voicePrompt,
                options: [.mixWithOthers, .duckOthers, .interruptSpokenAudioAndMixWithOthers]
            )
        } else {
            try? session.setCategory(
                .playback,
                mode: .default,
                options: [.mixWithOthers, .duckOthers]
            )
        }
        try? session.setActive(true)

        var queue: [PlaybackItem] = []
        if tones {
            if let sfxURL = Self.catalog.sfxURL(for: kind) {
                queue.append(.file(sfxURL))
            } else if let data = Self.fallbackToneLibrary[kind] {
                queue.append(.fallbackTone(data))
            }
        }

        if shouldSpeak {
            if let voiceURLs = Self.catalog.resolveVoiceURLs(for: trimmed) {
                queue.append(contentsOf: voiceURLs.map(PlaybackItem.file))
            } else {
                fallbackSpeechMessage = trimmed
            }
        }

        pendingItems = queue
        startNextStep(for: cueID)

        guard awaitingPlayer || awaitingSpeech || !pendingItems.isEmpty else {
            deactivateSession(for: cueID)
            return
        }

        safetyTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard let self, self.activeCueID == cueID else { return }
            self.safetyTask = nil
            self.cancelPendingTasks()
            self.clearAudioState()
            self.stopActivePlayback()
            self.deactivateSession(for: cueID, afterStopSpeaking: true)
        }
    }

    // MARK: - Haptics

    private func triggerHaptic(for kind: CueKind) {
        #if os(iOS)
        switch kind {
        case .countdown:
            lightImpact.prepare()
            lightImpact.impactOccurred()
        case .warning, .startWarmup:
            mediumImpact.prepare()
            mediumImpact.impactOccurred()
        case .startHard:
            heavyImpact.prepare()
            heavyImpact.impactOccurred()
        case .startRecovery:
            softImpact.prepare()
            softImpact.impactOccurred()
        case .pause, .resume:
            rigidImpact.prepare()
            rigidImpact.impactOccurred()
        case .complete:
            notificationFeedback.prepare()
            notificationFeedback.notificationOccurred(.success)
        }
        #elseif os(watchOS)
        let haptic: WKHapticType
        switch kind {
        case .countdown: haptic = .click
        case .warning: haptic = .directionUp
        case .startHard: haptic = .start
        case .startRecovery: haptic = .directionDown
        case .startWarmup: haptic = .notification
        case .pause: haptic = .stop
        case .resume: haptic = .start
        case .complete: haptic = .success
        }
        WKInterfaceDevice.current().play(haptic)
        #endif
    }

    // MARK: - Playback Lifecycle

    private func cancelPendingTasks() {
        safetyTask?.cancel()
        safetyTask = nil
        itemFallbackTask?.cancel()
        itemFallbackTask = nil
        cadenceTask?.cancel()
        cadenceTask = nil
        deactivationTask?.cancel()
        deactivationTask = nil
    }

    private func clearAudioState() {
        awaitingPlayer = false
        awaitingSpeech = false
        pendingItems.removeAll()
        fallbackSpeechMessage = nil
    }

    private func stopActivePlayback() {
        player?.delegate = nil
        player?.stop()
        player = nil
        speech.stopSpeaking(at: .immediate)
    }

    private func startNextStep(for cueID: Int) {
        guard cueID == activeCueID else { return }

        while !pendingItems.isEmpty {
            let item = pendingItems.removeFirst()
            if startPlayer(item, cueID: cueID) {
                return
            }
        }

        if let message = fallbackSpeechMessage {
            fallbackSpeechMessage = nil
            awaitingSpeech = true
            beginSpeaking(message, cueID: cueID)
            return
        }

        finishCueIfDone(cueID: cueID)
    }

    private func startPlayer(_ item: PlaybackItem, cueID: Int) -> Bool {
        let audioPlayer: AVAudioPlayer
        do {
            switch item {
            case .file(let url):
                audioPlayer = try AVAudioPlayer(contentsOf: url)
            case .fallbackTone(let data):
                audioPlayer = try AVAudioPlayer(data: data, fileTypeHint: AVFileType.wav.rawValue)
            }
        } catch {
            return false
        }

        Self.setCueID(cueID, on: audioPlayer)
        audioPlayer.delegate = self
        audioPlayer.prepareToPlay()
        guard audioPlayer.play() else {
            audioPlayer.delegate = nil
            return false
        }

        player = audioPlayer
        awaitingPlayer = true

        let watchdogDelay = max(0.20, audioPlayer.duration + 0.15)
        itemFallbackTask?.cancel()
        itemFallbackTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(watchdogDelay)) } catch { return }
            self?.handlePlayerFinished(cueID: cueID)
        }
        return true
    }

    private func beginSpeaking(_ message: String, cueID: Int) {
        guard cueID == activeCueID else { return }
        let utterance = AVSpeechUtterance(string: message)
        Self.setCueID(cueID, on: utterance)
        utterance.voice = Self.preferredEnglishVoice()
        speech.speak(utterance)
    }

    private func handlePlayerFinished(cueID: Int) {
        guard cueID == activeCueID else { return }
        itemFallbackTask?.cancel()
        itemFallbackTask = nil

        if let currentPlayer = player, Self.cueID(for: currentPlayer) == cueID {
            currentPlayer.delegate = nil
            player = nil
        }
        guard awaitingPlayer else { return }
        awaitingPlayer = false

        if !pendingItems.isEmpty || fallbackSpeechMessage != nil {
            cadenceTask?.cancel()
            cadenceTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
                guard let self, self.activeCueID == cueID else { return }
                self.cadenceTask = nil
                self.startNextStep(for: cueID)
            }
        } else {
            finishCueIfDone(cueID: cueID)
        }
    }

    private func handleSpeechFinished(cueID: Int) {
        guard cueID == activeCueID, awaitingSpeech else { return }
        awaitingSpeech = false
        finishCueIfDone(cueID: cueID)
    }

    private func finishCueIfDone(cueID: Int) {
        guard cueID == activeCueID, !awaitingPlayer, !awaitingSpeech,
              pendingItems.isEmpty, fallbackSpeechMessage == nil else { return }
        cancelPendingTasks()
        deactivateSession(for: cueID)
    }

    private func deactivateSession(for cueID: Int, afterStopSpeaking: Bool = false) {
        deactivationTask?.cancel()
        deactivationTask = nil

        guard activeCueID == cueID, !awaitingPlayer, !awaitingSpeech,
              pendingItems.isEmpty, fallbackSpeechMessage == nil else { return }

        let needsRetry: Bool
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            needsRetry = afterStopSpeaking
        } catch let error as NSError {
            needsRetry = afterStopSpeaking || error.code == AVAudioSession.ErrorCode.isBusy.rawValue
        }

        guard needsRetry else { return }

        deactivationTask = Task { @MainActor [weak self] in
            for attempt in 0..<3 {
                do {
                    try await Task.sleep(for: .milliseconds(150))
                } catch {
                    return
                }
                guard let self,
                      !Task.isCancelled,
                      self.activeCueID == cueID,
                      !self.awaitingPlayer,
                      !self.awaitingSpeech,
                      self.pendingItems.isEmpty,
                      self.fallbackSpeechMessage == nil else { return }
                do {
                    try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                    self.deactivationTask = nil
                    return
                } catch let error as NSError {
                    if error.code != AVAudioSession.ErrorCode.isBusy.rawValue || attempt == 2 {
                        self.deactivationTask = nil
                        return
                    }
                }
            }
        }
    }

    // MARK: - Cue Tagging (No Framework Subclassing)

    private static func setCueID(_ cueID: Int, on object: AnyObject) {
        objc_setAssociatedObject(
            object,
            &cueIDAssociationKey,
            NSNumber(value: cueID),
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
    }

    private nonisolated static func cueID(for object: AnyObject) -> Int? {
        (objc_getAssociatedObject(object, &cueIDAssociationKey) as? NSNumber)?.intValue
    }

    // MARK: - AVAudioPlayerDelegate

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard let cueID = Self.cueID(for: player) else { return }
        Task { @MainActor [weak self] in
            self?.handlePlayerFinished(cueID: cueID)
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        guard let cueID = Self.cueID(for: player) else { return }
        Task { @MainActor [weak self] in
            self?.handlePlayerFinished(cueID: cueID)
        }
    }

    // MARK: - AVSpeechSynthesizerDelegate

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        guard let cueID = Self.cueID(for: utterance) else { return }
        Task { @MainActor [weak self] in
            self?.handleSpeechFinished(cueID: cueID)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        guard let cueID = Self.cueID(for: utterance) else { return }
        Task { @MainActor [weak self] in
            self?.handleSpeechFinished(cueID: cueID)
        }
    }

    // MARK: - Fallback Voice & Tone Synthesis

    private static func preferredEnglishVoice() -> AVSpeechSynthesisVoice? {
        let locale = Locale.current
        if locale.language.languageCode?.identifier == "en" {
            let bcp47 = locale.identifier
                .split(separator: "@", maxSplits: 1)
                .first
                .map { $0.replacingOccurrences(of: "_", with: "-") } ?? locale.identifier
            if let voice = AVSpeechSynthesisVoice(language: bcp47) {
                return voice
            }
            if let voice = AVSpeechSynthesisVoice(language: locale.identifier) {
                return voice
            }
        }
        return AVSpeechSynthesisVoice(language: "en-US")
    }

    private static func makeFallbackToneWAV(_ segments: [(frequency: Double, duration: Double)]) -> Data {
        let sampleRate: UInt32 = 44_100
        let sampleRateDouble = Double(sampleRate)
        let peakAmplitude = 0.5623 * Double(Int16.max)
        let fadeLength = Int((0.005 * sampleRateDouble).rounded())

        var pcmSamples: [Int16] = []
        let estimatedSamples = segments.reduce(0) { $0 + max(1, Int(($1.duration * sampleRateDouble).rounded())) }
        pcmSamples.reserveCapacity(estimatedSamples)

        for segment in segments {
            let count = max(1, Int((segment.duration * sampleRateDouble).rounded()))
            guard segment.frequency > 0 else {
                pcmSamples.append(contentsOf: repeatElement(Int16(0), count: count))
                continue
            }
            let fade = min(fadeLength, count / 2)
            let angular = 2.0 * .pi * segment.frequency / sampleRateDouble
            for i in 0..<count {
                let envelope: Double
                if fade > 0 && i < fade {
                    envelope = 0.5 * (1.0 - cos(.pi * Double(i) / Double(fade)))
                } else if fade > 0 && i >= count - fade {
                    let remaining = count - 1 - i
                    envelope = 0.5 * (1.0 - cos(.pi * Double(remaining) / Double(fade)))
                } else {
                    envelope = 1.0
                }
                let sample = sin(angular * Double(i)) * peakAmplitude * envelope
                let clamped = max(Double(Int16.min), min(Double(Int16.max), sample.rounded()))
                pcmSamples.append(Int16(clamped))
            }
        }

        let dataByteCount = UInt32(pcmSamples.count * MemoryLayout<Int16>.size)
        var data = Data(capacity: 44 + Int(dataByteCount))

        func appendASCII(_ text: String) {
            data.append(contentsOf: text.utf8)
        }
        func appendLE(_ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendLE(_ value: UInt16) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        appendASCII("RIFF")
        appendLE(36 + dataByteCount)
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendLE(UInt32(16))
        appendLE(UInt16(1))
        appendLE(UInt16(1))
        appendLE(sampleRate)
        appendLE(sampleRate * 2)
        appendLE(UInt16(2))
        appendLE(UInt16(16))
        appendASCII("data")
        appendLE(dataByteCount)

        for sample in pcmSamples {
            var le = sample.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        return data
    }
}
