import Foundation
import AVFoundation
import UIKit
import QuartzCore

/// Phase 3 timeline rendering: AVMutableComposition multi-track
/// build (shared by preview + export), still-image segments,
/// subtitle burn-in via CoreAnimation tool, crossfade / dip-to-black
/// approximation via layer opacity ramps, MP4 export with progress.
///
/// Defensive by design: every clip insert is do/catch, failures land
/// in `warnings` and the export continues with the rest. The only
/// hard error is "no usable video clip at all".
@MainActor
final class TimelineExporter {
    struct Result {
        var url: URL
        var warnings: [String]
    }
    struct Built {
        var composition: AVMutableComposition
        var videoComposition: AVMutableVideoComposition?
        var audioMix: AVMutableAudioMix?
        var warnings: [String]
        var duration: Double
    }

    private let refsDir: URL
    private var session: AVAssetExportSession?
    private var cancelled = false

    init(refsDir: URL) { self.refsDir = refsDir }

    func cancel() {
        cancelled = true
        session?.cancelExport()
    }

    // MARK: Directories / cache

    private var exportsDir: URL {
        let dir = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("exports", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir
    }
    private var cacheDir: URL {
        let dir = FileManager.default.urls(
            for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("timeline-cache", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func cacheName(for urlString: String) -> String {
        // Stable dual hash + length (String.hashValue is random
        // per process; a single 64-bit hash collision would serve
        // the wrong media forever).
        var h1: UInt64 = 5381
        var h2: UInt64 = 1469598103934665603
        for byte in urlString.utf8 {
            h1 = h1 &* 33 &+ UInt64(byte)
            h2 = (h2 ^ UInt64(byte)) &* 1099511628211
        }
        let path = URL(string: urlString)?.path ?? urlString
        let ext = (path as NSString).pathExtension.lowercased()
        let cleanExt = ext.isEmpty || ext.count > 5
            || !ext.allSatisfy({ $0.isLetter || $0.isNumber })
            ? "bin" : ext
        return "src-\(String(h1, radix: 16))-\(String(h2, radix: 16))"
            + "-\(urlString.utf8.count).\(cleanExt)"
    }

    /// Resolve a clip source to a local file, downloading remote
    /// media into the cache first. Throws with a readable message.
    private func localFile(for clip: TimelineClip) async throws -> URL {
        if let file = clip.sourceFile {
            // Basename only — never escape refsDir via "../".
            let base = (file as NSString).lastPathComponent
            if !base.isEmpty, base != ".", base != ".." {
                let url = refsDir.appendingPathComponent(base)
                if FileManager.default.fileExists(atPath: url.path) {
                    return url
                }
            }
        }
        if let urlString = clip.sourceURL,
           let remote = URL(string: urlString),
           remote.scheme == "http" || remote.scheme == "https" {
            let dest = cacheDir.appendingPathComponent(
                cacheName(for: urlString))
            if let attrs = try? FileManager.default
                .attributesOfItem(atPath: dest.path),
               (attrs[.size] as? NSNumber)?.intValue ?? 0 > 0 {
                return dest
            }
            let (tmp, response) = try await URLSession.shared
                .download(from: remote)
            if let http = response as? HTTPURLResponse,
               !(200...299).contains(http.statusCode) {
                try? FileManager.default.removeItem(at: tmp)
                throw APIError(message: "下载失败 HTTP \(http.statusCode)")
            }
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: tmp, to: dest)
            return dest
        }
        throw APIError(message: "片段没有素材（还没生成）")
    }

    private func isImageClip(_ clip: TimelineClip, track: TimelineTrack,
                             project: Project) -> Bool {
        if track.kind == .image { return true }
        if let nodeID = clip.nodeID,
           let node = project.nodes.first(where: { $0.id == nodeID }) {
            return node.kind == .image
        }
        let ext = ((clip.sourceURL ?? clip.sourceFile ?? "") as NSString)
            .pathExtension.lowercased()
        return ["jpg", "jpeg", "png", "webp", "heic", "gif"].contains(ext)
    }

    // MARK: Composition build (preview + export share this)

    private struct VideoEntry {
        var clip: TimelineClip
        var track: AVMutableCompositionTrack
        var start: Double
        var end: Double
        var transform: CGAffineTransform
    }

    /// - Parameter burnSubtitles: attach the CoreAnimation overlay
    ///   (export only; preview overlays subtitle text in SwiftUI,
    ///   because the animation tool is unreliable in AVPlayer).
    func build(project: Project, doc: TimelineDoc,
               burnSubtitles: Bool) async throws -> Built {
        let doc = TimelineOps.sanitized(doc)
        let composition = AVMutableComposition()
        var warnings: [String] = []
        var videoEntries: [VideoEntry] = []
        var audioParams: [AVMutableAudioMixInputParameters] = []
        let size = doc.renderSize
        let renderSize = CGSize(width: size.width, height: size.height)

        func addAudio(clip: TimelineClip, asset: AVURLAsset,
                      effectiveDuration: Double) async {
            guard clip.volume > 0.001 else { return }
            if clip.volume > 1.001 {
                warnings.append(
                    "「\(clip.title)」音量超过 100%，导出按 100% 处理")
            }
            do {
                let srcTracks = try await asset.loadTracks(withMediaType: .audio)
                guard let src = srcTracks.first else { return }
                guard let compTrack = composition.addMutableTrack(
                    withMediaType: .audio,
                    preferredTrackID: kCMPersistentTrackID_Invalid)
                else { return }
                let assetDuration = try await asset.load(.duration).seconds
                let available = max(0, assetDuration - clip.trimStart)
                let sourceSpan = min(clip.duration * clip.speed, available)
                guard sourceSpan > 0.01 else { return }
                let range = CMTimeRange(
                    start: CMTime(seconds: clip.trimStart, preferredTimescale: 600),
                    duration: CMTime(seconds: sourceSpan, preferredTimescale: 600))
                let at = CMTime(seconds: clip.start, preferredTimescale: 600)
                try compTrack.insertTimeRange(range, of: src, at: at)
                let placed = min(effectiveDuration, sourceSpan / clip.speed)
                if abs(clip.speed - 1) > 0.001 || placed < clip.duration - 0.01 {
                    compTrack.scaleTimeRange(
                        CMTimeRange(start: at,
                                    duration: CMTime(seconds: sourceSpan,
                                                     preferredTimescale: 600)),
                        toDuration: CMTime(seconds: placed,
                                           preferredTimescale: 600))
                }
                let params = AVMutableAudioMixInputParameters(track: compTrack)
                applyVolume(params, clip: clip, placedDuration: placed)
                audioParams.append(params)
            } catch {
                warnings.append("「\(clip.title)」音频加入失败：\(error.localizedDescription)")
            }
        }

        // Video / image tracks (one composition track per clip so
        // overlaps and gaps never throw; gaps render black).
        for track in doc.tracks where track.kind == .video || track.kind == .image {
            // Desktop separates visible vs muted: the speaker toggle
            // on a video track mutes its audio, picture stays. A
            // muted image track is hidden.
            if track.muted && track.kind == .image { continue }
            let sortedClips = track.sortedClips
            for (clipIndex, clip) in sortedClips.enumerated() {
                if cancelled { throw APIError(message: "已取消导出") }
                // Adjacent next clip with an entering transition:
                // extend this clip into the fade window (desktop
                // crossfade uses the outgoing tail; without this the
                // incoming clip fades in from black instead).
                var transitionExtra = 0.0
                if clipIndex + 1 < sortedClips.count {
                    let next = sortedClips[clipIndex + 1]
                    if next.transition != "none",
                       abs(next.start - clip.end) < 0.05 {
                        transitionExtra = Self.fadeWindow(next)
                    }
                }
                do {
                    let file = try await localFile(for: clip)
                    let asset: AVURLAsset
                    if isImageClip(clip, track: track, project: project) {
                        // Generate the full source span so speed>1
                        // does not shorten the still on the timeline.
                        asset = try await stillSegment(
                            imageFile: file,
                            duration: (clip.duration + transitionExtra)
                                * clip.speed,
                            size: renderSize, fps: min(doc.fps, 10))
                    } else {
                        asset = AVURLAsset(url: file)
                    }
                    let srcTracks = try await asset.loadTracks(withMediaType: .video)
                    guard let src = srcTracks.first else {
                        warnings.append("「\(clip.title)」没有视频轨，已跳过")
                        continue
                    }
                    let assetDuration = try await asset.load(.duration).seconds
                    let trim = isImageClip(clip, track: track, project: project)
                        ? 0 : clip.trimStart
                    let available = max(0, assetDuration - trim)
                    let sourceSpan = min(
                        (clip.duration + transitionExtra) * clip.speed,
                        available)
                    guard sourceSpan > 0.01 else {
                        warnings.append("「\(clip.title)」源素材太短，已跳过")
                        continue
                    }
                    guard let compTrack = composition.addMutableTrack(
                        withMediaType: .video,
                        preferredTrackID: kCMPersistentTrackID_Invalid)
                    else { continue }
                    let range = CMTimeRange(
                        start: CMTime(seconds: trim, preferredTimescale: 600),
                        duration: CMTime(seconds: sourceSpan,
                                         preferredTimescale: 600))
                    let at = CMTime(seconds: clip.start, preferredTimescale: 600)
                    try compTrack.insertTimeRange(range, of: src, at: at)
                    let placed = sourceSpan / clip.speed
                    if abs(clip.speed - 1) > 0.001 {
                        compTrack.scaleTimeRange(
                            CMTimeRange(start: at,
                                        duration: CMTime(seconds: sourceSpan,
                                                         preferredTimescale: 600)),
                            toDuration: CMTime(seconds: placed,
                                               preferredTimescale: 600))
                    }
                    if placed < clip.duration - 0.05 {
                        warnings.append(
                            "「\(clip.title)」源素材只有 \(String(format: "%.1f", placed)) 秒，后面是黑场")
                    }
                    let natural = try await src.load(.naturalSize)
                    let preferred = try await src.load(.preferredTransform)
                    videoEntries.append(VideoEntry(
                        clip: clip, track: compTrack, start: clip.start,
                        end: clip.start + placed,
                        transform: Self.aspectFillTransform(
                            naturalSize: natural, preferred: preferred,
                            renderSize: renderSize)))
                    // The clip's own audio rides along (volume/fades),
                    // unless the track is muted.
                    if !track.muted {
                        await addAudio(clip: clip, asset: asset,
                                       effectiveDuration: min(
                                           placed, clip.duration))
                    }
                } catch {
                    warnings.append("「\(clip.title)」已跳过：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
                }
            }
        }

        // Audio tracks （配音 / 背景音乐）.
        for track in doc.tracks where track.kind == .audio {
            if track.muted { continue }
            for clip in track.sortedClips {
                do {
                    let file = try await localFile(for: clip)
                    let asset = AVURLAsset(url: file)
                    let assetDuration = try await asset.load(.duration).seconds
                    let available = max(0, assetDuration - clip.trimStart)
                    let placed = min(clip.duration, available / clip.speed)
                    if placed < clip.duration - 0.05 {
                        warnings.append(
                            "「\(clip.title)」音频只有 \(String(format: "%.1f", placed)) 秒")
                    }
                    await addAudio(clip: clip, asset: asset,
                                   effectiveDuration: placed)
                } catch {
                    warnings.append("「\(clip.title)」已跳过：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
                }
            }
        }

        guard !videoEntries.isEmpty else {
            let detail = warnings.isEmpty
                ? "时间线里还没有视频片段，先一键粗剪或把视频节点加入时间线"
                : warnings.joined(separator: "；")
            throw APIError(message: "没有可导出的视频：\(detail)")
        }

        let audibleDuration = doc.tracks
            .filter { !$0.muted }
            .map { $0.end }.max() ?? 0
        let total = max(audibleDuration,
                        videoEntries.map { $0.end }.max() ?? 0)
        // Extend the first video track with empty range so trailing
        // audio/subtitle time is not cut off by the composition end.
        if let first = videoEntries.first,
           composition.duration.seconds < total - 0.01 {
            let from = composition.duration
            let gap = CMTime(seconds: total, preferredTimescale: 600) - from
            if gap.seconds > 0.01 {
                first.track.insertEmptyTimeRange(
                    CMTimeRange(start: from, duration: gap))
            }
        }

        let videoComposition = makeVideoComposition(
            doc: doc, entries: videoEntries, total: total,
            renderSize: renderSize, burnSubtitles: burnSubtitles)
        let audioMix: AVMutableAudioMix?
        if audioParams.isEmpty {
            audioMix = nil
        } else {
            let mix = AVMutableAudioMix()
            mix.inputParameters = audioParams
            audioMix = mix
        }
        return Built(composition: composition,
                     videoComposition: videoComposition,
                     audioMix: audioMix, warnings: warnings,
                     duration: total)
    }

    private func applyVolume(_ params: AVMutableAudioMixInputParameters,
                             clip: TimelineClip, placedDuration: Double) {
        // AVMutableAudioMix volume range is 0...1.
        let vol = Float(max(0, min(1, clip.volume)))
        let start = CMTime(seconds: clip.start, preferredTimescale: 600)
        let fadeIn = min(clip.fadeIn, placedDuration)
        let fadeOut = min(clip.fadeOut, placedDuration)
        if fadeIn > 0.01 {
            params.setVolume(0, at: start)
            params.setVolumeRamp(
                fromStartVolume: 0, toEndVolume: vol,
                timeRange: CMTimeRange(
                    start: start,
                    duration: CMTime(seconds: fadeIn, preferredTimescale: 600)))
        } else {
            params.setVolume(vol, at: start)
        }
        if fadeOut > 0.01 {
            let fadeStart = CMTime(
                seconds: clip.start + max(0, placedDuration - fadeOut),
                preferredTimescale: 600)
            params.setVolumeRamp(
                fromStartVolume: vol, toEndVolume: 0,
                timeRange: CMTimeRange(
                    start: fadeStart,
                    duration: CMTime(seconds: fadeOut, preferredTimescale: 600)))
        }
    }

    static func aspectFillTransform(naturalSize: CGSize,
                                    preferred: CGAffineTransform,
                                    renderSize: CGSize) -> CGAffineTransform {
        let rect = CGRect(origin: .zero, size: naturalSize).applying(preferred)
        let srcW = abs(rect.width), srcH = abs(rect.height)
        guard srcW > 1, srcH > 1 else { return preferred }
        let scale = max(renderSize.width / srcW, renderSize.height / srcH)
        let tx = (renderSize.width - srcW * scale) / 2 - rect.minX * scale
        let ty = (renderSize.height - srcH * scale) / 2 - rect.minY * scale
        return preferred
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: tx, y: ty))
    }

    // MARK: Video composition (instructions + subtitle overlay)

    private func makeVideoComposition(doc: TimelineDoc,
                                      entries: [VideoEntry], total: Double,
                                      renderSize: CGSize,
                                      burnSubtitles: Bool)
        -> AVMutableVideoComposition {
        let comp = AVMutableVideoComposition()
        comp.renderSize = renderSize
        comp.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, doc.fps)))

        // Segment boundaries: every clip edge + transition fade ends.
        var bounds: Set<Double> = [0, total]
        for e in entries {
            bounds.insert(e.start)
            bounds.insert(e.end)
            if e.clip.transition != "none" {
                bounds.insert(min(e.end, e.start + Self.fadeWindow(e.clip)))
            }
        }
        let sorted = bounds.filter { $0 >= 0 && $0 <= total + 0.001 }.sorted()
        var instructions: [AVMutableVideoCompositionInstruction] = []
        for i in sorted.indices.dropLast() {
            let segStart = sorted[i], segEnd = sorted[i + 1]
            guard segEnd - segStart > 0.001 else { continue }
            let mid = (segStart + segEnd) / 2
            let active = entries
                .filter { mid >= $0.start && mid < $0.end }
                .sorted { $0.start < $1.start }
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(
                start: CMTime(seconds: segStart, preferredTimescale: 600),
                duration: CMTime(seconds: segEnd - segStart,
                                 preferredTimescale: 600))
            instruction.backgroundColor = UIColor.black.cgColor
            // Topmost (latest-starting) first.
            instruction.layerInstructions = active.reversed().map { entry in
                let layer = AVMutableVideoCompositionLayerInstruction(
                    assetTrack: entry.track)
                layer.setTransform(entry.transform,
                                   at: CMTime(seconds: segStart,
                                              preferredTimescale: 600))
                let isTop = entry.clip.id == active.last?.clip.id
                if isTop, entry.clip.transition != "none" {
                    let window = Self.fadeWindow(entry.clip)
                    let fadeEnd = entry.start + window
                    if segStart < fadeEnd {
                        // crossfade: fade in over previous clip.
                        // black: same fade, but previous clip is
                        // ramped out below -> dip through black bg.
                        let from = Float(max(0, min(1,
                            (segStart - entry.start) / window)))
                        let to = Float(max(0, min(1,
                            (min(segEnd, fadeEnd) - entry.start) / window)))
                        layer.setOpacityRamp(
                            fromStartOpacity: from, toEndOpacity: to,
                            timeRange: CMTimeRange(
                                start: CMTime(seconds: segStart,
                                              preferredTimescale: 600),
                                duration: CMTime(
                                    seconds: min(segEnd, fadeEnd) - segStart,
                                    preferredTimescale: 600)))
                    }
                } else if entry.clip.transition == "black" {
                    layer.setOpacity(1, at: CMTime(
                        seconds: segStart, preferredTimescale: 600))
                }
                // Dip-to-black: when the top clip enters with
                // "black", ramp the clip underneath out quickly.
                if !isTop, let top = active.last,
                   top.clip.transition == "black",
                   segStart < top.start + Self.fadeWindow(top.clip) {
                    let window = Self.fadeWindow(top.clip)
                    let from = Float(max(0, min(1,
                        1 - (segStart - top.start) / window)))
                    let to = Float(max(0, min(1,
                        1 - (segEnd - top.start) / window)))
                    layer.setOpacityRamp(
                        fromStartOpacity: from, toEndOpacity: to,
                        timeRange: CMTimeRange(
                            start: CMTime(seconds: segStart,
                                          preferredTimescale: 600),
                            duration: CMTime(seconds: segEnd - segStart,
                                             preferredTimescale: 600)))
                }
                return layer
            }
            instructions.append(instruction)
        }
        comp.instructions = instructions

        if burnSubtitles {
            let subs = TimelineOps.burnInClipsWithKind(doc)
            if !subs.isEmpty {
                comp.animationTool = Self.subtitleOverlayTool(
                    clips: subs, renderSize: renderSize)
            }
        }
        return comp
    }

    private static func fadeWindow(_ clip: TimelineClip) -> Double {
        max(0.1, min(0.6, clip.duration / 2))
    }

    /// Burned-in subtitles: one CATextLayer per clip, opacity
    /// keyframed to its timeline window. Layer space origin is
    /// bottom-left, so a small y sits at the bottom of the frame.
    private static func subtitleOverlayTool(
        clips: [(clip: TimelineClip, kind: TrackKind)],
        renderSize: CGSize)
        -> AVVideoCompositionCoreAnimationTool {
        let parent = CALayer()
        parent.frame = CGRect(origin: .zero, size: renderSize)
        let videoLayer = CALayer()
        videoLayer.frame = parent.frame
        parent.addSublayer(videoLayer)

        let fontSize = max(20, renderSize.width * 0.045)
        for (index, entry) in clips.enumerated() {
            let clip = entry.clip
            let isTextTrack = entry.kind == .text
            let layer = CATextLayer()
            layer.string = clip.text
            layer.font = UIFont.boldSystemFont(ofSize: fontSize)
            layer.fontSize = fontSize
            layer.foregroundColor = UIColor.white.cgColor
            layer.alignmentMode = .center
            layer.isWrapped = true
            layer.contentsScale = 2
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = 0.9
            layer.shadowRadius = 3
            layer.shadowOffset = CGSize(width: 0, height: -1)
            let width = renderSize.width * 0.88
            // Height grows with line count so long cues are not
            // clipped to a fixed 3-line box.
            let charsPerLine = max(8, Int(width / fontSize))
            let lineCount = max(1, Int(ceil(
                Double(clip.text.count) / Double(charsPerLine))))
            let height = fontSize * 1.35 * Double(min(lineCount, 6))
            // Overlapping cues stack instead of painting over
            // each other at the same y.
            let overlapIndex = clips[..<index].filter {
                $0.kind == entry.kind
                    && $0.clip.start < clip.end
                    && clip.start < $0.clip.end
            }.count
            let baseY = isTextTrack
                ? renderSize.height * 0.72
                : renderSize.height * 0.06
            let y = baseY + CGFloat(overlapIndex) * (height + 6)
            layer.frame = CGRect(x: (renderSize.width - width) / 2, y: y,
                                 width: width, height: height)
            layer.opacity = 0
            let anim = CAKeyframeAnimation(keyPath: "opacity")
            let fade = min(0.15, clip.duration / 4)
            let f1 = NSNumber(value: fade / max(0.01, clip.duration))
            let f2 = NSNumber(value: 1 - fade / max(0.01, clip.duration))
            anim.values = [0, 1, 1, 0]
            anim.keyTimes = [0, f1, f2, 1]
            anim.beginTime = clip.start <= 0.001
                ? AVCoreAnimationBeginTimeAtZero : clip.start
            anim.duration = clip.duration
            anim.fillMode = .both
            anim.isRemovedOnCompletion = false
            layer.add(anim, forKey: "subtitle-window")
            parent.addSublayer(layer)
        }
        return AVVideoCompositionCoreAnimationTool(
            postProcessingAsVideoLayer: videoLayer, in: parent)
    }

    // MARK: Still image segment

    /// Render a still image into a short MP4 (cached by file +
    /// duration + size) so it can join the composition like video.
    private func stillSegment(imageFile: URL, duration: Double,
                              size: CGSize, fps: Int) async throws -> AVURLAsset {
        let attrs = try? FileManager.default
            .attributesOfItem(atPath: imageFile.path)
        let stamp = Int((attrs?[.modificationDate] as? Date)?
            .timeIntervalSince1970 ?? 0)
        let bytes = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        let key = "\(imageFile.lastPathComponent)-\(stamp)-\(bytes)"
            + "-\(Int((duration * 1000).rounded()))"
            + "-\(Int(size.width))x\(Int(size.height))"
        let dest = cacheDir.appendingPathComponent("still-\(key).mp4")
        if FileManager.default.fileExists(atPath: dest.path) {
            return AVURLAsset(url: dest)
        }
        guard let image = UIImage(contentsOfFile: imageFile.path) else {
            throw APIError(message: "图片读不出来")
        }
        let writer = try AVAssetWriter(outputURL: dest, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
        ]
        let input = AVAssetWriterInput(mediaType: .video,
                                       outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String:
                    kCVPixelFormatType_32ARGB,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height),
            ])
        guard writer.canAdd(input) else {
            throw APIError(message: "静帧写入器初始化失败")
        }
        writer.add(input)
        guard writer.startWriting() else {
            throw APIError(message: "静帧写入失败：\(writer.error?.localizedDescription ?? "")")
        }
        writer.startSession(atSourceTime: .zero)
        guard let buffer = Self.pixelBuffer(from: image, size: size) else {
            writer.cancelWriting()
            throw APIError(message: "图片渲染失败")
        }
        let frames = max(1, Int((duration * Double(fps)).rounded()))
        for frame in 0..<frames {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            let time = CMTime(value: CMTimeValue(frame),
                              timescale: CMTimeScale(fps))
            if !adaptor.append(buffer, withPresentationTime: time) {
                writer.cancelWriting()
                try? FileManager.default.removeItem(at: dest)
                throw APIError(message: "静帧写入失败：\(writer.error?.localizedDescription ?? "")")
            }
        }
        input.markAsFinished()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            writer.finishWriting { cont.resume() }
        }
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: dest)
            throw APIError(message: "静帧生成失败：\(writer.error?.localizedDescription ?? "")")
        }
        return AVURLAsset(url: dest)
    }

    private static func pixelBuffer(from image: UIImage,
                                    size: CGSize) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, Int(size.width), Int(size.height),
            kCVPixelFormatType_32ARGB, attrs as CFDictionary, &buffer)
        guard status == kCVReturnSuccess, let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: Int(size.width), height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)
        else { return nil }
        ctx.setFillColor(UIColor.black.cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))
        guard let cg = image.cgImage else { return nil }
        // Aspect-fill, honoring image orientation via size swap check.
        let imgSize = image.size
        let scale = max(size.width / imgSize.width,
                        size.height / imgSize.height)
        let drawSize = CGSize(width: imgSize.width * scale,
                              height: imgSize.height * scale)
        let drawRect = CGRect(
            x: (size.width - drawSize.width) / 2,
            y: (size.height - drawSize.height) / 2,
            width: drawSize.width, height: drawSize.height)
        ctx.draw(cg, in: drawRect)
        return buffer
    }

    // MARK: Export

    func export(project: Project, doc: TimelineDoc,
                progress: @escaping @MainActor (Double) -> Void)
        async throws -> Result {
        cancelled = false
        let built = try await build(project: project, doc: doc,
                                    burnSubtitles: true)
        if cancelled { throw APIError(message: "已取消导出") }
        let safeName = ProjectPackage.safeFilename(project.name)
        let stamp = Int(Date().timeIntervalSince1970)
        let unique = UUID().uuidString.prefix(6).lowercased()
        let outURL = exportsDir.appendingPathComponent(
            "\(safeName)-\(stamp)-\(unique).mp4")
        guard let exportSession = AVAssetExportSession(
            asset: built.composition,
            presetName: AVAssetExportPresetHighestQuality)
        else { throw APIError(message: "导出会话创建失败") }
        session = exportSession
        exportSession.outputURL = outURL
        exportSession.outputFileType = .mp4
        exportSession.videoComposition = built.videoComposition
        exportSession.audioMix = built.audioMix
        exportSession.shouldOptimizeForNetworkUse = true

        let poller = Task { @MainActor [weak self] in
            while let self, let s = self.session,
                  s.status == .waiting || s.status == .exporting {
                progress(Double(s.progress))
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            exportSession.exportAsynchronously { cont.resume() }
        }
        poller.cancel()
        let status = exportSession.status
        let error = exportSession.error
        session = nil
        switch status {
        case .completed:
            progress(1)
            return Result(url: outURL, warnings: built.warnings)
        case .cancelled:
            try? FileManager.default.removeItem(at: outURL)
            throw APIError(message: "已取消导出")
        default:
            try? FileManager.default.removeItem(at: outURL)
            throw APIError(message: "导出失败：\(error?.localizedDescription ?? "未知错误")")
        }
    }

    /// SRT / VTT / FCPXML sidecar files in Documents/exports.
    func writeSidecar(project: Project, doc: TimelineDoc,
                      kind: String) throws -> URL {
        let base = ProjectPackage.safeFilename(project.name)
        let doc = TimelineOps.sanitized(doc)
        let text: String
        let ext: String
        switch kind {
        case "vtt", "srt":
            guard !TimelineOps.subtitleClips(doc).isEmpty else {
                throw APIError(
                    message: "字幕轨是空的（或已静音），没有可导出的字幕")
            }
            text = kind == "vtt" ? TimelineOps.vttString(doc)
                                 : TimelineOps.srtString(doc)
            ext = kind
        case "fcpxml":
            guard doc.clipCount > 0 else {
                throw APIError(message: "时间线是空的，没有可导出的工程")
            }
            text = TimelineOps.fcpxmlString(doc, projectName: project.name)
            ext = "fcpxml"
        default:
            throw APIError(message: "不支持的导出格式：\(kind)")
        }
        let url = exportsDir.appendingPathComponent("\(base).\(ext)")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

// MARK: - AppStore export entry points

extension AppStore {
    /// Kick off an MP4 export; progress/result land in exportState
    /// for TimelineView (and the agent export_timeline tool).
    func exportTimeline(projectID: UUID) {
        guard !exportState.isRunning,
              let project = project(id: projectID) else { return }
        exportProjectID = projectID
        exportState = .running(progress: 0)
        let exporter = TimelineExporter(refsDir: refsDir)
        activeExporter = exporter
        let doc = project.timeline
        exportTask = Task { [weak self] in
            do {
                let result = try await exporter.export(
                    project: project, doc: doc) { value in
                    guard let self, self.exportProjectID == projectID,
                          self.exportState.isRunning else { return }
                    self.exportState = .running(
                        progress: min(1, max(0, value)))
                }
                self?.exportState = .done(url: result.url,
                                          warnings: result.warnings)
            } catch {
                self?.exportState = .failed(
                    message: (error as? LocalizedError)?.errorDescription
                        ?? error.localizedDescription)
            }
            self?.activeExporter = nil
        }
    }

    func cancelExport() {
        activeExporter?.cancel()
        exportTask?.cancel()
    }

    /// Write an SRT/VTT/FCPXML sidecar; returns its URL for sharing.
    func exportSidecar(projectID: UUID, kind: String) throws -> URL {
        guard let project = project(id: projectID) else {
            throw APIError(message: "项目不存在")
        }
        let exporter = TimelineExporter(refsDir: refsDir)
        return try exporter.writeSidecar(
            project: project, doc: project.timeline, kind: kind)
    }
}
