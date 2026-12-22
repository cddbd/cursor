import Foundation
import Speech
import AVFoundation

/// Phase 7 on-device transcription fallback (no backend / backend
/// has no whisper): SFSpeechRecognizer zh-CN over a local audio
/// file. Not in the CI self-test list (Speech/AVFoundation).
/// Requires NSSpeechRecognitionUsageDescription in Info.plist;
/// microphone permission is already declared for recording, but
/// file transcription itself does not record.
///
/// Honest limits: recognition quality/timing is Apple's, segments
/// are word-group approximations; long files may be truncated by
/// the recognizer (Apple caps ~1 minute per request on some
/// locales) — the error is surfaced, not hidden.
enum SpeechTranscriber {
    struct TranscribeError: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    static func requestAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    /// Transcribe a local audio file (m4a/caf/wav/mp3). Returns
    /// phrase-level segments grouped from word timings.
    static func transcribe(fileURL: URL,
                           locale: String = "zh-CN")
        async throws -> [TranscriptSegment] {
        guard await requestAuthorization() else {
            throw TranscribeError(
                message: "语音识别权限被拒绝，去系统设置里允许 BeefTV"
                    + " 使用语音识别，或配置后端 Whisper 转写")
        }
        guard let recognizer = SFSpeechRecognizer(
            locale: Locale(identifier: locale)),
              recognizer.isAvailable else {
            throw TranscribeError(
                message: "本机语音识别不可用（\(locale)），"
                    + "配置后端 Whisper 再试")
        }
        let request = SFSpeechURLRecognitionRequest(url: fileURL)
        request.shouldReportPartialResults = false
        // Prefer on-device when the locale supports it (offline,
        // no length surprises); otherwise Apple may use its server.
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        let segments: [SFTranscriptionSegment] =
            try await withCheckedThrowingContinuation { continuation in
                var resumed = false
                recognizer.recognitionTask(with: request) {
                    result, error in
                    if resumed { return }
                    if let error {
                        resumed = true
                        continuation.resume(throwing: TranscribeError(
                            message: "本机转写失败："
                                + error.localizedDescription))
                        return
                    }
                    guard let result, result.isFinal else { return }
                    resumed = true
                    continuation.resume(
                        returning: result.bestTranscription.segments)
                }
            }
        let grouped = group(segments: segments.map {
            (start: $0.timestamp, duration: $0.duration,
             text: $0.substring)
        })
        if grouped.isEmpty {
            throw TranscribeError(
                message: "没识别出语音内容，确认素材里有人声再试")
        }
        return grouped
    }

    /// Word segments -> subtitle phrases: break on >0.8s gaps or
    /// ~18 characters, whichever comes first.
    static func group(segments: [(start: Double, duration: Double,
                                  text: String)])
        -> [TranscriptSegment] {
        var out: [TranscriptSegment] = []
        var current: TranscriptSegment? = nil
        for seg in segments {
            let text = seg.text.trimmingCharacters(
                in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let end = seg.start + max(0.1, seg.duration)
            if var cur = current,
               seg.start - cur.end <= 0.8,
               cur.text.count + text.count <= 18 {
                cur.text += text
                cur.end = end
                current = cur
            } else {
                if let cur = current { out.append(cur) }
                current = TranscriptSegment(start: seg.start, end: end,
                                            text: text)
            }
        }
        if let cur = current { out.append(cur) }
        return out
    }
}

/// Extract a video's audio track to a temp m4a (for on-device
/// transcription of local video files).
enum AudioExtractor {
    static func extractM4A(from asset: AVURLAsset) async -> URL? {
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "beeftv-audio-\(UUID().uuidString.prefix(8)).m4a")
        guard let session = AVAssetExportSession(
            asset: asset, presetName: AVAssetExportPresetAppleM4A)
        else { return nil }
        session.outputURL = output
        session.outputFileType = .m4a
        await withCheckedContinuation {
            (continuation: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { continuation.resume() }
        }
        guard session.status == .completed else {
            try? FileManager.default.removeItem(at: output)
            return nil
        }
        return output
    }
}
