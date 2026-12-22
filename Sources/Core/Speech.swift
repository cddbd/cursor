import Foundation
import AVFoundation

/// On-device speech: TTS render-to-file, playback, voice recording.
///
/// Why on-device by default: the muse proxy's /models (live-checked
/// 2026-12-22) exposes muse-spark / muse-image(-2.0) / muse-video(-2.0)
/// and NO audio model, so /audio/speech has nothing to call. Audio nodes
/// therefore synthesize with AVSpeechSynthesizer and render to a .caf
/// file in Documents/refs — real offline 配音. If the user later
/// configures an audio model in Settings, Generation.swift switches to
/// the remote endpoint instead. This file imports AVFoundation and is
/// deliberately NOT in the CI self-test compile list.

struct SpeechError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

// MARK: - TTS render to file

enum SpeechRenderer {
    /// Render `text` to an audio file at `url` (.caf). Voice presets map
    /// to system Chinese voices + pitch tweaks; emotion adjusts pitch /
    /// rate. Honest limits: this is the system voice, not a cloned one.
    static func render(text: String, voice preset: String, speed: Double,
                       emotion: String, to url: URL) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SpeechError(message: "台词是空的，先写一句再生成配音")
        }
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = pickVoice(preset: preset)
        var rate = Double(AVSpeechUtteranceDefaultSpeechRate) * max(0.5, min(2.0, speed))
        var pitch: Float = 1.0
        switch preset {
        case "童声": pitch = 1.55
        case "女声": pitch = 1.08
        case "男声": pitch = 0.88
        default: break
        }
        switch emotion {
        case "开心": pitch *= 1.15; rate *= 1.05
        case "悲伤": pitch *= 0.88; rate *= 0.9
        case "愤怒": pitch *= 0.94; rate *= 1.1
        case "平静": rate *= 0.92
        case "激动": pitch *= 1.22; rate *= 1.12
        default: break
        }
        utterance.rate = Float(max(0.1, min(0.95, rate)))
        utterance.pitchMultiplier = max(0.5, min(2.0, pitch))
        utterance.volume = 1.0

        try? FileManager.default.removeItem(at: url)
        let box = RenderBox()
        let key = UUID()
        register(box, key: key)
        defer { unregister(key: key) }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            box.continuation = cont
            box.outputURL = url
            box.synthesizer.write(utterance) { buffer in
                box.handle(buffer)
            }
        }
    }

    private static func pickVoice(preset: String) -> AVSpeechSynthesisVoice? {
        let zh = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("zh") }
        if zh.isEmpty { return AVSpeechSynthesisVoice(language: "zh-CN") }
        // Prefer mainland voices, then vary by preset so 女声/男声 differ
        // when the system offers more than one Chinese voice.
        let sorted = zh.sorted { a, b in
            let am = a.language == "zh-CN" ? 0 : 1
            let bm = b.language == "zh-CN" ? 0 : 1
            if am != bm { return am < bm }
            return a.name < b.name
        }
        switch preset {
        case "男声": return sorted.last
        default: return sorted.first
        }
    }

    // The synthesizer must outlive the async call; a registry retains
    // the box until the final (empty) buffer arrives.
    private static var active: [UUID: RenderBox] = [:]
    private static let lock = NSLock()
    private static func register(_ box: RenderBox, key: UUID) {
        lock.lock(); active[key] = box; lock.unlock()
    }
    private static func unregister(key: UUID) {
        lock.lock(); active[key] = nil; lock.unlock()
    }

    private final class RenderBox {
        let synthesizer = AVSpeechSynthesizer()
        var continuation: CheckedContinuation<Void, Error>?
        var outputURL: URL?
        private var file: AVAudioFile?
        private var finished = false
        private let lock = NSLock()

        func handle(_ buffer: AVAudioBuffer) {
            lock.lock()
            defer { lock.unlock() }
            guard !finished else { return }
            guard let pcm = buffer as? AVAudioPCMBuffer else {
                finish(error: SpeechError(message: "本机语音合成返回了无法识别的音频"))
                return
            }
            if pcm.frameLength == 0 {
                // Final empty buffer = synthesis complete.
                if file == nil {
                    finish(error: SpeechError(
                        message: "本机语音合成没有产出音频，检查台词或换个声音再试"))
                } else {
                    finish(error: nil)
                }
                return
            }
            do {
                if file == nil {
                    guard let url = outputURL else {
                        finish(error: SpeechError(message: "音频输出路径丢失"))
                        return
                    }
                    file = try AVAudioFile(
                        forWriting: url,
                        settings: pcm.format.settings,
                        commonFormat: pcm.format.commonFormat,
                        interleaved: pcm.format.isInterleaved)
                }
                try file?.write(from: pcm)
            } catch {
                finish(error: SpeechError(
                    message: "写入音频文件失败：\(error.localizedDescription)"))
            }
        }

        private func finish(error: Error?) {
            guard !finished else { return }
            finished = true
            file = nil   // flush + close
            let cont = continuation
            continuation = nil
            if let error { cont?.resume(throwing: error) }
            else { cont?.resume() }
        }
    }
}

// MARK: - Playback (audio node editor / assets)

final class AudioPlayback: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var playingKey: String? = nil
    private var player: AVAudioPlayer?

    func toggle(url: URL, key: String) {
        if playingKey == key {
            stop()
            return
        }
        stop()
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
            player = try AVAudioPlayer(contentsOf: url)
            player?.delegate = self
            player?.prepareToPlay()
            if player?.play() == true {
                playingKey = key
            }
        } catch {
            playingKey = nil
        }
    }

    func stop() {
        player?.stop()
        player = nil
        playingKey = nil
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { [weak self] in
            self?.playingKey = nil
            self?.player = nil
        }
    }
}

// MARK: - Recording (audio node 录音）

final class AudioRecorderBox: NSObject, ObservableObject {
    @Published var isRecording = false
    private var recorder: AVAudioRecorder?
    private var currentURL: URL?

    /// Start recording to `url` (.m4a). Asks for mic permission first;
    /// Info.plist carries NSMicrophoneUsageDescription.
    func start(to url: URL) async throws {
        let granted = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            AVAudioSession.sharedInstance().requestRecordPermission { ok in
                cont.resume(returning: ok)
            }
        }
        guard granted else {
            throw SpeechError(message: "没有麦克风权限，去系统设置里给 BeefTV 打开")
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default,
                                options: [.defaultToSpeaker])
        try session.setActive(true)
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44100.0,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        try? FileManager.default.removeItem(at: url)
        recorder = try AVAudioRecorder(url: url, settings: settings)
        recorder?.prepareToRecord()
        guard recorder?.record() == true else {
            throw SpeechError(message: "录音没能启动，再试一次")
        }
        currentURL = url
        isRecording = true
    }

    /// Stop and return the recorded file URL (nil if nothing recorded).
    @discardableResult
    func stop() -> URL? {
        recorder?.stop()
        recorder = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false)
        let url = currentURL
        currentURL = nil
        return url
    }
}
