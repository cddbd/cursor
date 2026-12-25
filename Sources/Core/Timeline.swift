import Foundation

/// Phase 3 pure timeline logic: multi-track document, editing ops
/// (move/snap/split/trim/ripple/speed), subtitle SRT/VTT, FCPXML
/// export, and node -> clip / rough-cut construction. Foundation only
/// so CI self-tests compile and exercise it before every IPA build.
/// AVFoundation rendering lives in TimelineExport.swift; SwiftUI in
/// TimelineView.swift. Naming follows upstream types/timeline.ts
/// (track kinds video/audio/subtitle/text/image, transitionIn,
/// sourceStart -> trimStart, speed 0.25...4).

// MARK: - Document model

enum TrackKind: String, Codable, CaseIterable {
    case video, audio, subtitle, text, image

    var label: String {
        switch self {
        case .video: return "视频"
        case .audio: return "音频"
        case .subtitle: return "字幕"
        case .text: return "文本"
        case .image: return "图片"
        }
    }
    var icon: String {
        switch self {
        case .video: return "film"
        case .audio: return "waveform"
        case .subtitle: return "captions.bubble"
        case .text: return "textformat"
        case .image: return "photo"
        }
    }
}

/// One clip on a track. `start`/`duration` are timeline seconds;
/// `trimStart` is the offset into the source media, so the source
/// span consumed is duration * speed. `transition` is the entering
/// transition: "none" / "crossfade" / "black" (upstream crossfade /
/// dip_to_black). `text` carries subtitle/text content.
struct TimelineClip: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var trackID: UUID
    var nodeID: UUID? = nil
    var title: String = ""
    var start: Double = 0
    var duration: Double = 3
    var trimStart: Double = 0
    var speed: Double = 1
    var volume: Double = 1
    var fadeIn: Double = 0
    var fadeOut: Double = 0
    var text: String = ""
    var sourceURL: String? = nil
    var sourceFile: String? = nil   // filename in Documents/refs
    var transition: String = "none"

    var end: Double { start + duration }
    /// Seconds of source media this clip consumes.
    var sourceSpan: Double { duration * speed }
    var isTextual: Bool { !text.isEmpty }

    static let transitions = ["none", "crossfade", "black"]
    static func transitionLabel(_ t: String) -> String {
        switch t {
        case "crossfade": return "叠化"
        case "black": return "黑场"
        default: return "无"
        }
    }

    init(id: UUID = UUID(), trackID: UUID, nodeID: UUID? = nil,
         title: String = "", start: Double = 0, duration: Double = 3,
         trimStart: Double = 0, speed: Double = 1, volume: Double = 1,
         fadeIn: Double = 0, fadeOut: Double = 0, text: String = "",
         sourceURL: String? = nil, sourceFile: String? = nil,
         transition: String = "none") {
        self.id = id; self.trackID = trackID; self.nodeID = nodeID
        self.title = title; self.start = start; self.duration = duration
        self.trimStart = trimStart; self.speed = speed; self.volume = volume
        self.fadeIn = fadeIn; self.fadeOut = fadeOut; self.text = text
        self.sourceURL = sourceURL; self.sourceFile = sourceFile
        self.transition = transition
    }

    private enum CodingKeys: String, CodingKey {
        case id, trackID, nodeID, title, start, duration, trimStart, speed
        case volume, fadeIn, fadeOut, text, sourceURL, sourceFile, transition
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil ?? UUID()
        trackID = (try? c.decodeIfPresent(UUID.self, forKey: .trackID)) ?? nil ?? UUID()
        nodeID = (try? c.decodeIfPresent(UUID.self, forKey: .nodeID)) ?? nil
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? nil ?? ""
        start = (try? c.decodeIfPresent(Double.self, forKey: .start)) ?? nil ?? 0
        duration = (try? c.decodeIfPresent(Double.self, forKey: .duration)) ?? nil ?? 3
        trimStart = (try? c.decodeIfPresent(Double.self, forKey: .trimStart)) ?? nil ?? 0
        speed = (try? c.decodeIfPresent(Double.self, forKey: .speed)) ?? nil ?? 1
        volume = (try? c.decodeIfPresent(Double.self, forKey: .volume)) ?? nil ?? 1
        fadeIn = (try? c.decodeIfPresent(Double.self, forKey: .fadeIn)) ?? nil ?? 0
        fadeOut = (try? c.decodeIfPresent(Double.self, forKey: .fadeOut)) ?? nil ?? 0
        text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? nil ?? ""
        sourceURL = (try? c.decodeIfPresent(String.self, forKey: .sourceURL)) ?? nil
        sourceFile = (try? c.decodeIfPresent(String.self, forKey: .sourceFile)) ?? nil
        transition = (try? c.decodeIfPresent(String.self, forKey: .transition)) ?? nil ?? "none"
    }
}

struct TimelineTrack: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var kind: TrackKind
    var name: String
    var muted: Bool = false
    var clips: [TimelineClip] = []

    /// End of the last clip on this track (0 when empty).
    var end: Double { clips.map { $0.end }.max() ?? 0 }
    var sortedClips: [TimelineClip] { clips.sorted { $0.start < $1.start } }

    init(id: UUID = UUID(), kind: TrackKind, name: String,
         muted: Bool = false, clips: [TimelineClip] = []) {
        self.id = id; self.kind = kind; self.name = name
        self.muted = muted; self.clips = clips
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, name, muted, clips
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil ?? UUID()
        kind = (try? c.decodeIfPresent(TrackKind.self, forKey: .kind)) ?? nil ?? .video
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil ?? kind.label
        muted = (try? c.decodeIfPresent(Bool.self, forKey: .muted)) ?? nil ?? false
        clips = (try? c.decodeIfPresent([TimelineClip].self, forKey: .clips)) ?? nil ?? []
        // Clips always carry their owning track id, even if an old /
        // hand-edited file disagrees.
        for i in clips.indices { clips[i].trackID = id }
    }
}

struct TimelineDoc: Codable, Equatable {
    var tracks: [TimelineTrack] = []
    var aspectRatio: String = "9:16"
    var fps: Int = 30

    init(tracks: [TimelineTrack] = [], aspectRatio: String = "9:16",
         fps: Int = 30) {
        self.tracks = tracks; self.aspectRatio = aspectRatio; self.fps = fps
    }

    /// Desktop default layout: 主视频 / 配音 / 背景音乐 / 字幕.
    static var `default`: TimelineDoc {
        TimelineDoc(tracks: [
            TimelineTrack(kind: .video, name: "主视频"),
            TimelineTrack(kind: .audio, name: "配音"),
            TimelineTrack(kind: .audio, name: "背景音乐"),
            TimelineTrack(kind: .subtitle, name: "字幕"),
        ])
    }

    var duration: Double { tracks.map { $0.end }.max() ?? 0 }
    var clipCount: Int { tracks.reduce(0) { $0 + $1.clips.count } }
    var isEmpty: Bool { clipCount == 0 }

    func track(id: UUID) -> TimelineTrack? { tracks.first { $0.id == id } }
    func firstTrack(kind: TrackKind) -> TimelineTrack? {
        tracks.first { $0.kind == kind }
    }
    /// The 配音 track (first audio track), 背景音乐 is the second.
    var voiceTrack: TimelineTrack? { firstTrack(kind: .audio) }
    var musicTrack: TimelineTrack? {
        tracks.filter { $0.kind == .audio }.dropFirst().first
            ?? firstTrack(kind: .audio)
    }
    func clip(id: UUID) -> TimelineClip? {
        for t in tracks {
            if let c = t.clips.first(where: { $0.id == id }) { return c }
        }
        return nil
    }

    /// Render size for the doc aspect (export + preview overlay).
    var renderSize: (width: Int, height: Int) {
        switch aspectRatio {
        case "16:9": return (1280, 720)
        case "1:1": return (1080, 1080)
        case "4:3": return (960, 720)
        case "3:4": return (720, 960)
        case "21:9": return (1280, 548)
        case "2:3": return (720, 1080)
        case "3:2": return (1080, 720)
        case "4:5": return (864, 1080)
        case "5:4": return (1080, 864)
        default: return (720, 1280)   // 9:16
        }
    }

    private enum CodingKeys: String, CodingKey {
        case tracks, aspectRatio, fps
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tracks = (try? c.decodeIfPresent([TimelineTrack].self, forKey: .tracks))
            ?? nil ?? []
        aspectRatio = (try? c.decodeIfPresent(String.self, forKey: .aspectRatio))
            ?? nil ?? "9:16"
        fps = (try? c.decodeIfPresent(Int.self, forKey: .fps)) ?? nil ?? 30
        if tracks.isEmpty { tracks = TimelineDoc.default.tracks }
        if fps <= 0 { fps = 30 }
    }
}

// MARK: - Editing ops (pure: doc in, doc out)

enum TimelineOps {
    static let minClipDuration: Double = 0.1
    static let snapThreshold: Double = 0.25
    static let speedRange: ClosedRange<Double> = 0.25...4

    static func totalDuration(_ doc: TimelineDoc) -> Double { doc.duration }

    /// Clamp every numeric field into a sane range; drops nothing.
    /// Hard cap so corrupt/hand-edited values (1e308) can never
    /// overflow Int conversions in timestamps / FCPXML / export.
    static let maxTimelineSeconds: Double = 4 * 3600

    static func sanitized(_ doc: TimelineDoc) -> TimelineDoc {
        var out = doc
        if out.tracks.isEmpty { out.tracks = TimelineDoc.default.tracks }
        out.fps = max(1, min(60, out.fps))
        out.aspectRatio = ParamCompat.sanitizeAspect(out.aspectRatio)
        var seenTrackIDs = Set<UUID>()
        var seenClipIDs = Set<UUID>()
        for ti in out.tracks.indices {
            if seenTrackIDs.contains(out.tracks[ti].id) {
                out.tracks[ti].id = UUID()
            }
            seenTrackIDs.insert(out.tracks[ti].id)
            for ci in out.tracks[ti].clips.indices {
                var c = out.tracks[ti].clips[ci]
                if seenClipIDs.contains(c.id) { c.id = UUID() }
                seenClipIDs.insert(c.id)
                c.trackID = out.tracks[ti].id
                c.start = clamp(finite(c.start, fallback: 0),
                                0, maxTimelineSeconds)
                c.duration = clamp(finite(c.duration, fallback: 3),
                                   minClipDuration, maxTimelineSeconds)
                c.trimStart = clamp(finite(c.trimStart, fallback: 0),
                                    0, maxTimelineSeconds)
                c.speed = clamp(finite(c.speed, fallback: 1),
                                speedRange.lowerBound, speedRange.upperBound)
                c.volume = clamp(finite(c.volume, fallback: 1), 0, 1.5)
                c.fadeIn = clamp(finite(c.fadeIn, fallback: 0), 0, c.duration)
                c.fadeOut = clamp(finite(c.fadeOut, fallback: 0), 0, c.duration)
                // Fades must not overlap each other.
                if c.fadeIn + c.fadeOut > c.duration, c.duration > 0 {
                    let scale = c.duration / (c.fadeIn + c.fadeOut)
                    c.fadeIn *= scale
                    c.fadeOut *= scale
                }
                if !TimelineClip.transitions.contains(c.transition) {
                    c.transition = "none"
                }
                out.tracks[ti].clips[ci] = c
            }
            out.tracks[ti].clips.sort { $0.start < $1.start }
        }
        return out
    }

    private static func finite(_ v: Double, fallback: Double) -> Double {
        v.isFinite ? v : fallback
    }
    private static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        max(lo, min(hi, v))
    }

    /// Human-readable problems; empty means the doc is exportable.
    static func validate(_ doc: TimelineDoc) -> [String] {
        var issues: [String] = []
        for track in doc.tracks {
            for clip in track.clips {
                if !clip.start.isFinite || clip.start < 0 {
                    issues.append("「\(clip.title)」起始时间不合法")
                }
                if !clip.duration.isFinite || clip.duration <= 0 {
                    issues.append("「\(clip.title)」时长不合法")
                }
                if clip.trimStart < 0 {
                    issues.append("「\(clip.title)」裁剪起点为负")
                }
                if clip.speed < speedRange.lowerBound
                    || clip.speed > speedRange.upperBound {
                    issues.append("「\(clip.title)」倍速超出 0.25–4")
                }
                if clip.fadeIn + clip.fadeOut > clip.duration + 0.001 {
                    issues.append("「\(clip.title)」淡入淡出重叠")
                }
                if clip.volume < 0 || clip.volume > 1.5 {
                    issues.append("「\(clip.title)」音量不合法")
                }
            }
            if hasOverlap(track) {
                issues.append("轨道「\(track.name)」有片段重叠")
            }
        }
        return issues
    }

    static func hasOverlap(_ track: TimelineTrack) -> Bool {
        !overlappingPairs(track).isEmpty
    }

    /// Pairs of clip ids that overlap on one track (touching edges
    /// do not count as overlapping).
    static func overlappingPairs(_ track: TimelineTrack) -> [(UUID, UUID)] {
        let sorted = track.sortedClips
        var pairs: [(UUID, UUID)] = []
        for i in sorted.indices {
            for j in sorted.indices where j > i {
                if sorted[j].start >= sorted[i].end - 0.0001 { break }
                pairs.append((sorted[i].id, sorted[j].id))
            }
        }
        return pairs
    }

    /// Clips under the playhead across all tracks.
    static func clipsAt(_ doc: TimelineDoc, time: Double) -> [TimelineClip] {
        doc.tracks.flatMap { track in
            track.clips.filter { time >= $0.start && time < $0.end }
        }
    }

    // MARK: Add / remove / duplicate

    @discardableResult
    static func addClip(_ doc: TimelineDoc, clip: TimelineClip) -> TimelineDoc {
        var out = doc
        guard let ti = out.tracks.firstIndex(where: { $0.id == clip.trackID })
        else { return out }
        var c = clip
        c.start = max(0, c.start)
        c.duration = max(minClipDuration, c.duration)
        out.tracks[ti].clips.append(c)
        out.tracks[ti].clips.sort { $0.start < $1.start }
        return out
    }

    static func removeClip(_ doc: TimelineDoc, clipID: UUID) -> TimelineDoc {
        var out = doc
        for ti in out.tracks.indices {
            out.tracks[ti].clips.removeAll { $0.id == clipID }
        }
        return out
    }

    /// Delete and pull every later clip on the same track left by the
    /// removed clip's duration (ripple delete).
    static func rippleDelete(_ doc: TimelineDoc, clipID: UUID) -> TimelineDoc {
        var out = doc
        guard let clip = doc.clip(id: clipID),
              let ti = out.tracks.firstIndex(where: { $0.id == clip.trackID })
        else { return out }
        out.tracks[ti].clips.removeAll { $0.id == clipID }
        out.tracks[ti].clips.sort { $0.start < $1.start }
        var floor = 0.0
        for ci in out.tracks[ti].clips.indices {
            // Clips starting inside the deleted span shift too (they
            // were after its start); the floor keeps them out of the
            // previous clip.
            if out.tracks[ti].clips[ci].start >= clip.start - 0.0001 {
                out.tracks[ti].clips[ci].start = max(
                    floor, out.tracks[ti].clips[ci].start - clip.duration)
            }
            floor = max(floor, out.tracks[ti].clips[ci].end)
        }
        out.tracks[ti].clips.sort { $0.start < $1.start }
        return out
    }

    /// Copy placed right after the original on the same track.
    /// Returns the doc and the new clip id (nil when not found).
    static func duplicateClip(_ doc: TimelineDoc, clipID: UUID)
        -> (doc: TimelineDoc, newID: UUID?) {
        guard let clip = doc.clip(id: clipID) else { return (doc, nil) }
        var copy = clip
        copy.id = UUID()
        copy.start = clip.end
        copy.title = clip.title.isEmpty ? "副本" : clip.title + " 副本"
        // Ripple-insert: later clips on the track shift right so the
        // copy never lands on top of the next clip.
        var out = doc
        if let ti = out.tracks.firstIndex(
            where: { $0.id == clip.trackID }) {
            for ci in out.tracks[ti].clips.indices
            where out.tracks[ti].clips[ci].start >= clip.end - 0.0001
                && out.tracks[ti].clips[ci].id != clip.id {
                out.tracks[ti].clips[ci].start += copy.duration
            }
        }
        return (addClip(out, clip: copy), copy.id)
    }

    // MARK: Move + snap

    /// Snap candidates: timeline zero, the playhead, and every other
    /// clip edge (all tracks — aligning to a subtitle edge is useful).
    static func snapCandidates(_ doc: TimelineDoc, excluding clipID: UUID?,
                               playhead: Double?) -> [Double] {
        var out: [Double] = [0]
        if let playhead, playhead.isFinite { out.append(max(0, playhead)) }
        for track in doc.tracks {
            for clip in track.clips where clip.id != clipID {
                out.append(clip.start)
                out.append(clip.end)
            }
        }
        return out
    }

    /// Snap a proposed clip start (or its end) to the nearest
    /// candidate within the threshold. Returns the adjusted start.
    static func snappedStart(proposed: Double, duration: Double,
                             candidates: [Double],
                             threshold: Double = snapThreshold) -> Double {
        var best = max(0, proposed)
        var bestDist = threshold
        for cand in candidates {
            let dStart = abs(cand - proposed)
            if dStart <= bestDist {
                bestDist = dStart
                best = max(0, cand)
            }
            // Snap the clip's end onto the candidate instead.
            let endStart = cand - duration
            let dEnd = abs(cand - (proposed + duration))
            if endStart >= 0, dEnd < bestDist {
                bestDist = dEnd
                best = endStart
            }
        }
        return best
    }

    static func moveClip(_ doc: TimelineDoc, clipID: UUID, toStart: Double,
                         playhead: Double? = nil, snap: Bool = true) -> TimelineDoc {
        var out = doc
        guard let clip = doc.clip(id: clipID),
              let ti = out.tracks.firstIndex(where: { $0.id == clip.trackID }),
              let ci = out.tracks[ti].clips.firstIndex(where: { $0.id == clipID })
        else { return out }
        var target = max(0, finite(toStart, fallback: clip.start))
        if snap {
            target = snappedStart(
                proposed: target, duration: clip.duration,
                candidates: snapCandidates(doc, excluding: clipID,
                                           playhead: playhead))
        }
        out.tracks[ti].clips[ci].start = target
        out.tracks[ti].clips.sort { $0.start < $1.start }
        return out
    }

    // MARK: Split / trim / speed

    /// Split at an absolute timeline time. No-op when the cut is not
    /// strictly inside the clip. The right half's trimStart advances
    /// by the left half's source span; fades stay on the outer edges.
    static func splitClip(_ doc: TimelineDoc, clipID: UUID, at time: Double)
        -> (doc: TimelineDoc, rightID: UUID?) {
        guard let clip = doc.clip(id: clipID),
              time > clip.start + minClipDuration / 2,
              time < clip.end - minClipDuration / 2
        else { return (doc, nil) }
        var out = doc
        guard let ti = out.tracks.firstIndex(where: { $0.id == clip.trackID }),
              let ci = out.tracks[ti].clips.firstIndex(where: { $0.id == clipID })
        else { return (doc, nil) }
        let leftDuration = time - clip.start
        var left = clip
        left.duration = leftDuration
        left.fadeOut = 0
        left.fadeIn = min(left.fadeIn, leftDuration)
        var right = clip
        right.id = UUID()
        right.start = time
        right.duration = clip.duration - leftDuration
        right.trimStart = clip.trimStart + leftDuration * clip.speed
        right.fadeIn = 0
        right.fadeOut = min(right.fadeOut, right.duration)
        right.transition = "none"
        out.tracks[ti].clips[ci] = left
        out.tracks[ti].clips.append(right)
        out.tracks[ti].clips.sort { $0.start < $1.start }
        return (out, right.id)
    }

    enum TrimEdge { case leading, trailing }

    /// Trim by a signed delta. Leading: positive delta moves the
    /// start right (duration shrinks, trimStart advances); negative
    /// extends left, bounded by trimStart >= 0 and start >= 0.
    /// Trailing: positive delta extends the end.
    static func trimClip(_ doc: TimelineDoc, clipID: UUID,
                         edge: TrimEdge, delta: Double) -> TimelineDoc {
        guard let clip = doc.clip(id: clipID) else { return doc }
        switch edge {
        case .trailing:
            return resizeClip(doc, clipID: clipID, newStart: clip.start,
                              newDuration: clip.duration + delta)
        case .leading:
            var d = delta
            // Cannot extend left past the source head or time zero.
            let maxExtend = min(clip.trimStart / max(0.0001, clip.speed),
                                clip.start)
            d = max(-maxExtend, d)
            d = min(d, clip.duration - minClipDuration)
            return resizeClip(doc, clipID: clipID,
                              newStart: clip.start + d,
                              newDuration: clip.duration - d,
                              trimDelta: d * clip.speed)
        }
    }

    /// Absolute resize (UI drags compute from a captured snapshot, so
    /// no drift). trimDelta adjusts the source offset for leading
    /// trims; trailing trims pass 0.
    static func resizeClip(_ doc: TimelineDoc, clipID: UUID,
                           newStart: Double, newDuration: Double,
                           trimDelta: Double = 0) -> TimelineDoc {
        var out = doc
        guard let clip = doc.clip(id: clipID),
              let ti = out.tracks.firstIndex(where: { $0.id == clip.trackID }),
              let ci = out.tracks[ti].clips.firstIndex(where: { $0.id == clipID })
        else { return out }
        out.tracks[ti].clips[ci].start = max(0, finite(newStart, fallback: clip.start))
        out.tracks[ti].clips[ci].duration = max(
            minClipDuration, finite(newDuration, fallback: clip.duration))
        out.tracks[ti].clips[ci].trimStart = max(0, clip.trimStart + trimDelta)
        out.tracks[ti].clips[ci].fadeIn = min(
            out.tracks[ti].clips[ci].fadeIn, out.tracks[ti].clips[ci].duration)
        out.tracks[ti].clips[ci].fadeOut = min(
            out.tracks[ti].clips[ci].fadeOut, out.tracks[ti].clips[ci].duration)
        out.tracks[ti].clips.sort { $0.start < $1.start }
        return out
    }

    /// Change speed keeping the source span constant: timeline
    /// duration scales inversely (2x speed = half the duration).
    static func setSpeed(_ doc: TimelineDoc, clipID: UUID,
                         speed: Double) -> TimelineDoc {
        var out = doc
        guard let clip = doc.clip(id: clipID),
              let ti = out.tracks.firstIndex(where: { $0.id == clip.trackID }),
              let ci = out.tracks[ti].clips.firstIndex(where: { $0.id == clipID })
        else { return out }
        let newSpeed = clamp(finite(speed, fallback: 1),
                             speedRange.lowerBound, speedRange.upperBound)
        let span = clip.sourceSpan
        out.tracks[ti].clips[ci].speed = newSpeed
        out.tracks[ti].clips[ci].duration = max(
            minClipDuration, span / newSpeed)
        let newDuration = out.tracks[ti].clips[ci].duration
        out.tracks[ti].clips[ci].fadeIn = min(
            out.tracks[ti].clips[ci].fadeIn, newDuration)
        out.tracks[ti].clips[ci].fadeOut = min(
            out.tracks[ti].clips[ci].fadeOut,
            max(0, newDuration - out.tracks[ti].clips[ci].fadeIn))
        out.tracks[ti].clips.sort { $0.start < $1.start }
        return out
    }

    /// Generic field edit for the inspector (volume/fades/text/...).
    static func updateClip(_ doc: TimelineDoc, clipID: UUID,
                           _ body: (inout TimelineClip) -> Void) -> TimelineDoc {
        var out = doc
        guard let clip = doc.clip(id: clipID),
              let ti = out.tracks.firstIndex(where: { $0.id == clip.trackID }),
              let ci = out.tracks[ti].clips.firstIndex(where: { $0.id == clipID })
        else { return out }
        body(&out.tracks[ti].clips[ci])
        return sanitized(out)
    }

    // MARK: Subtitles (SRT / VTT)

    /// Subtitle-track clips only (SRT/VTT export). A muted subtitle
    /// track is hidden everywhere (preview, burn-in, sidecars),
    /// matching desktop visible=false.
    static func subtitleClips(_ doc: TimelineDoc) -> [TimelineClip] {
        doc.tracks
            .filter { $0.kind == .subtitle && !$0.muted }
            .flatMap { $0.clips }
            .filter { !$0.text.trimmingCharacters(
                in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.start < $1.start }
    }

    /// Everything burned into the picture: subtitles + text clips,
    /// with the owning track kind (text sits higher than subtitles;
    /// never guess the kind from the clip title).
    static func burnInClipsWithKind(_ doc: TimelineDoc)
        -> [(clip: TimelineClip, kind: TrackKind)] {
        doc.tracks
            .filter { ($0.kind == .subtitle || $0.kind == .text)
                && !$0.muted }
            .flatMap { track in track.clips.map { (clip: $0, kind: track.kind) } }
            .filter { !$0.clip.text.trimmingCharacters(
                in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.clip.start < $1.clip.start }
    }

    static func burnInClips(_ doc: TimelineDoc) -> [TimelineClip] {
        burnInClipsWithKind(doc).map { $0.clip }
    }

    /// Cue text that cannot break SRT/VTT block structure: no blank
    /// lines, no "-->" timing arrow inside the text.
    static func cueText(_ raw: String, vtt: Bool = false) -> String {
        let lines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var text = lines.joined(separator: "\n")
            .replacingOccurrences(of: "-->", with: "->")
        if vtt {
            text = text.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        return text
    }

    /// Export cues with overlaps resolved: a cue ends where the
    /// next one starts (players reject / misrender stacked cues).
    private static func exportCues(_ doc: TimelineDoc) -> [TimelineClip] {
        let clips = subtitleClips(sanitized(doc))
        var out: [TimelineClip] = []
        for (i, clip) in clips.enumerated() {
            var cue = clip
            if i + 1 < clips.count, clips[i + 1].start > cue.start,
               cue.end > clips[i + 1].start {
                cue.duration = clips[i + 1].start - cue.start
            }
            if cue.duration >= 0.04 { out.append(cue) }
        }
        return out
    }

    static func srtTimestamp(_ seconds: Double) -> String {
        timestamp(seconds, separator: ",")
    }
    static func vttTimestamp(_ seconds: Double) -> String {
        timestamp(seconds, separator: ".")
    }
    private static func timestamp(_ seconds: Double, separator: String) -> String {
        let safe = seconds.isFinite
            ? min(max(0, seconds), maxTimelineSeconds) : 0
        let totalMs = Int((safe * 1000).rounded())
        let ms = totalMs % 1000
        let s = (totalMs / 1000) % 60
        let m = (totalMs / 60000) % 60
        let h = totalMs / 3600000
        return String(format: "%02d:%02d:%02d%@%03d", h, m, s, separator, ms)
    }

    static func srtString(_ doc: TimelineDoc) -> String {
        exportCues(doc).enumerated().map { i, clip in
            "\(i + 1)\n\(srtTimestamp(clip.start)) --> \(srtTimestamp(clip.end))\n\(cueText(clip.text))\n"
        }.joined(separator: "\n")
    }

    static func vttString(_ doc: TimelineDoc) -> String {
        var out = "WEBVTT\n\n"
        out += exportCues(doc).map { clip in
            "\(vttTimestamp(clip.start)) --> \(vttTimestamp(clip.end))\n\(cueText(clip.text, vtt: true))\n"
        }.joined(separator: "\n")
        return out
    }

    /// Parse SRT (also tolerates VTT timestamps / missing indices)
    /// into subtitle clips on the given track.
    static func parseSRT(_ text: String, trackID: UUID) -> [TimelineClip] {
        var normalized = text
        if normalized.hasPrefix("\u{FEFF}") { normalized.removeFirst() }
        normalized = normalized
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var clips: [TimelineClip] = []
        for block in normalized.components(separatedBy: "\n\n") {
            let lines = block.components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if let first = lines.first,
               first.hasPrefix("WEBVTT") || first.hasPrefix("NOTE")
                || first == "STYLE" || first == "REGION" {
                continue
            }
            guard let timingIndex = lines.firstIndex(where: {
                $0.contains("-->")
            }) else { continue }
            let parts = lines[timingIndex].components(separatedBy: "-->")
            // VTT cue settings follow the end time ("align:start …").
            let endToken = parts.count == 2
                ? (parts[1].split(separator: " ").first.map(String.init)
                   ?? parts[1]) : ""
            guard parts.count == 2,
                  let start = parseTimestamp(parts[0]),
                  let end = parseTimestamp(endToken),
                  end > start, start <= maxTimelineSeconds
            else { continue }
            let body = lines.dropFirst(timingIndex + 1)
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            clips.append(TimelineClip(
                trackID: trackID, title: String(body.prefix(24)),
                start: start, duration: end - start, text: body))
        }
        return clips.sorted { $0.start < $1.start }
    }

    static func parseTimestamp(_ raw: String) -> Double? {
        let t = raw.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ",", with: ".")
        let parts = t.split(separator: ":").map(String.init)
        func num(_ s: String) -> Double? { Double(s) }
        switch parts.count {
        case 3:
            guard let h = num(parts[0]), let m = num(parts[1]),
                  let s = num(parts[2]),
                  h >= 0, (0..<60).contains(m), (0..<60).contains(s)
            else { return nil }
            return h * 3600 + m * 60 + s
        case 2:
            guard let m = num(parts[0]), let s = num(parts[1]),
                  m >= 0, (0..<60).contains(s) else { return nil }
            return m * 60 + s
        default:
            return nil
        }
    }

    // MARK: FCPXML export (best effort, FCPXML 1.10)

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Rational time at the doc fps, e.g. 180/30s.
    static func fcpxmlTime(_ seconds: Double, fps: Int) -> String {
        let safe = seconds.isFinite
            ? min(max(0, seconds), maxTimelineSeconds) : 0
        let frames = Int((safe * Double(max(1, fps))).rounded())
        return "\(frames)/\(max(1, fps))s"
    }

    /// FCPXML 1.10 mirroring desktop timeline-fcpxml.ts: visual
    /// clips form a sequential spine (gaps explicit, overlaps pushed
    /// later), audio/subtitle/text clips are connected children of
    /// the spine entry covering their start, with parent-local
    /// offsets and negative/positive lanes. Muted tracks excluded.
    /// Speed/fades/transitions are not represented (desktop FCPXML
    /// drops them too); volume is adjust-volume dB.
    static func fcpxmlString(_ rawDoc: TimelineDoc,
                             projectName: String) -> String {
        let doc = sanitized(rawDoc)
        let fps = max(1, min(60, doc.fps))
        let size = doc.renderSize
        func frames(_ seconds: Double) -> Int {
            Int((min(max(0, seconds), maxTimelineSeconds)
                 * Double(fps)).rounded())
        }
        func time(_ frameCount: Int) -> String {
            "\(max(0, frameCount))/\(fps)s"
        }
        func volumeDB(_ volume: Double) -> String? {
            if abs(volume - 1) < 0.01 { return nil }
            if volume <= 0.001 { return "-96dB" }
            return String(format: "%.1fdB", 20 * log10(volume))
        }

        var assetIDs: [UUID: String] = [:]
        var resources: [String] = [
            "    <format id=\"r0\" name=\"FFVideoFormat\(size.width)x\(size.height)p\(fps)\" "
            + "frameDuration=\"1/\(fps)s\" width=\"\(size.width)\" "
            + "height=\"\(size.height)\" colorSpace=\"1-1-1 (Rec. 709)\"/>",
            "    <effect id=\"rTitle\" name=\"Basic Title\" "
            + "uid=\".../Titles.localized/Basic Text.localized/"
            + "Basic Title.localized/Basic Title.moti\"/>",
        ]
        var counter = 0
        for track in doc.tracks where !track.muted {
            for clip in track.sortedClips {
                guard clip.sourceURL != nil || clip.sourceFile != nil
                else { continue }
                counter += 1
                let rid = "r\(counter)"
                assetIDs[clip.id] = rid
                let src: String
                if let url = clip.sourceURL, !url.isEmpty {
                    src = url
                } else {
                    // Relative media/ path like the desktop package,
                    // never a fake absolute Documents path.
                    let base = ((clip.sourceFile ?? "") as NSString)
                        .lastPathComponent
                    src = "media/" + base
                }
                let hasVideo = track.kind == .video || track.kind == .image
                let hasAudio = track.kind == .audio || track.kind == .video
                let assetDuration = track.kind == .image
                    ? "0s"
                    : time(frames(clip.trimStart + clip.sourceSpan))
                resources.append(
                    "    <asset id=\"\(rid)\" name=\"\(xmlEscape(clip.title))\" "
                    + "start=\"0s\" duration=\"\(assetDuration)\" "
                    + "hasVideo=\"\(hasVideo ? 1 : 0)\" "
                    + "hasAudio=\"\(hasAudio ? 1 : 0)\""
                    + (hasVideo ? " format=\"r0\"" : "") + ">"
                    + "<media-rep kind=\"original-media\" "
                    + "src=\"\(xmlEscape(src))\"/></asset>")
            }
        }

        struct SpineEntry {
            var offset: Int          // timeline frames
            var start: Int           // source frames (0 for gap)
            var duration: Int
            var clip: TimelineClip?
            var connected: [String] = []
        }
        var spine: [SpineEntry] = []
        var cursor = 0
        let visualTracks = doc.tracks.filter {
            ($0.kind == .video || $0.kind == .image) && !$0.muted
        }
        let visualClips = visualTracks
            .flatMap { $0.sortedClips }
            .filter { assetIDs[$0.id] != nil }
            .sorted { $0.start < $1.start }
        for clip in visualClips {
            let target = max(cursor, frames(clip.start))
            if target > cursor {
                spine.append(SpineEntry(offset: cursor, start: 0,
                                        duration: target - cursor,
                                        clip: nil))
                cursor = target
            }
            let duration = max(1, frames(clip.duration))
            spine.append(SpineEntry(
                offset: cursor,
                start: frames(clip.trimStart),
                duration: duration, clip: clip))
            cursor += duration
        }
        let totalFrames = max(cursor, frames(doc.duration), fps)
        if totalFrames > cursor {
            spine.append(SpineEntry(offset: cursor, start: 0,
                                    duration: totalFrames - cursor,
                                    clip: nil))
            cursor = totalFrames
        }

        // Connected clips anchored to the covering spine entry.
        var audioLane = 0
        var textLane = 0
        for track in doc.tracks where !track.muted
            && track.kind != .video && track.kind != .image {
            let lane: Int
            if track.kind == .audio {
                audioLane -= 1; lane = audioLane
            } else {
                textLane += 1; lane = textLane
            }
            for clip in track.sortedClips {
                let clipOffset = frames(clip.start)
                guard let parentIndex = spine.firstIndex(where: {
                    clipOffset >= $0.offset
                        && clipOffset < $0.offset + $0.duration
                }) ?? (spine.isEmpty ? nil : spine.count - 1)
                else { continue }
                let parent = spine[parentIndex]
                let localOffset = parent.start
                    + (clipOffset - parent.offset)
                let duration = max(1, frames(clip.duration))
                let element: String
                if let rid = assetIDs[clip.id] {
                    let db = volumeDB(clip.volume)
                    let open = "        <asset-clip ref=\"\(rid)\" "
                        + "lane=\"\(lane)\" offset=\"\(time(localOffset))\" "
                        + "name=\"\(xmlEscape(clip.title))\" "
                        + "start=\"\(time(frames(clip.trimStart)))\" "
                        + "duration=\"\(time(duration))\""
                    element = db.map {
                        open + "><adjust-volume amount=\"\($0)\"/>"
                            + "</asset-clip>"
                    } ?? (open + "/>")
                } else {
                    let label = clip.text.isEmpty ? clip.title : clip.text
                    element = "        <title ref=\"rTitle\" "
                        + "lane=\"\(lane)\" offset=\"\(time(localOffset))\" "
                        + "duration=\"\(time(duration))\" "
                        + "name=\"\(xmlEscape(label))\">"
                        + "<text><text-style ref=\"ts1\">"
                        + xmlEscape(label)
                        + "</text-style></text>"
                        + "<text-style-def id=\"ts1\">"
                        + "<text-style font=\"Helvetica\" fontSize=\"48\" "
                        + "fontColor=\"1 1 1 1\" alignment=\"center\"/>"
                        + "</text-style-def></title>"
                }
                spine[parentIndex].connected.append(element)
            }
        }

        var spineLines: [String] = []
        for entry in spine {
            if let clip = entry.clip, let rid = assetIDs[clip.id] {
                let db = volumeDB(clip.volume)
                var inner = entry.connected
                if let db {
                    inner.insert(
                        "        <adjust-volume amount=\"\(db)\"/>", at: 0)
                }
                let open = "        <asset-clip ref=\"\(rid)\" "
                    + "offset=\"\(time(entry.offset))\" "
                    + "name=\"\(xmlEscape(clip.title))\" "
                    + "start=\"\(time(entry.start))\" "
                    + "duration=\"\(time(entry.duration))\" format=\"r0\""
                if inner.isEmpty {
                    spineLines.append(open + "/>")
                } else {
                    spineLines.append(open + ">")
                    spineLines.append(contentsOf: inner)
                    spineLines.append("        </asset-clip>")
                }
            } else {
                let open = "        <gap name=\"空隙\" "
                    + "offset=\"\(time(entry.offset))\" start=\"0s\" "
                    + "duration=\"\(time(entry.duration))\""
                if entry.connected.isEmpty {
                    spineLines.append(open + "/>")
                } else {
                    spineLines.append(open + ">")
                    spineLines.append(contentsOf: entry.connected)
                    spineLines.append("        </gap>")
                }
            }
        }

        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE fcpxml>
        <fcpxml version="1.10">
          <resources>
        \(resources.joined(separator: "\n"))
          </resources>
          <library>
            <event name="\(xmlEscape(projectName))">
              <project name="\(xmlEscape(projectName))">
                <sequence format="r0" duration="\(time(cursor))" tcStart="0s" tcFormat="NDF" audioLayout="stereo" audioRate="48k">
                  <spine>
        \(spineLines.joined(separator: "\n"))
                  </spine>
                </sequence>
              </project>
            </event>
          </library>
        </fcpxml>
        """
    }
}

// MARK: - Node -> clip / rough cut construction

enum TimelineFactory {
    /// Rough spoken-duration estimate for a TTS line (~4.5 chars/s
    /// Chinese), used until the real audio is probed at export.
    static func estimateSpeechDuration(_ text: String) -> Double {
        let chars = text.trimmingCharacters(in: .whitespacesAndNewlines).count
        guard chars > 0 else { return 3 }
        return max(1.5, min(60, Double(chars) / 4.5))
    }

    /// Clip for one canvas node placed at `start` on its natural
    /// track. Returns nil for kinds that do not belong on a timeline
    /// (storyboard is expanded by storyboardClips instead).
    static func clip(for node: CanvasNode, in doc: TimelineDoc,
                     start: Double) -> TimelineClip? {
        switch node.kind {
        case .video:
            guard let track = doc.firstTrack(kind: .video) else { return nil }
            return TimelineClip(
                trackID: track.id, nodeID: node.id, title: node.title,
                start: start, duration: Double(max(1, node.duration)),
                sourceURL: node.resultURL,
                sourceFile: node.localResultFile)
        case .image:
            guard let track = doc.firstTrack(kind: .video) else { return nil }
            return TimelineClip(
                trackID: track.id, nodeID: node.id, title: node.title,
                start: start, duration: 3, sourceURL: node.resultURL,
                sourceFile: node.localResultFile ?? node.referenceFile)
        case .audio:
            guard let track = doc.voiceTrack else { return nil }
            return TimelineClip(
                trackID: track.id, nodeID: node.id, title: node.title,
                start: start,
                duration: estimateSpeechDuration(node.prompt),
                sourceFile: node.audioFile)
        case .text, .markdown:
            guard let track = doc.firstTrack(kind: .subtitle) else { return nil }
            let body = node.prompt.trimmingCharacters(
                in: .whitespacesAndNewlines)
            return TimelineClip(
                trackID: track.id, nodeID: node.id, title: node.title,
                start: start,
                duration: estimateSpeechDuration(body),
                text: body.isEmpty ? node.title : body)
        case .storyboard, .subject, .group, .director:
            return nil
        }
    }

    /// Append one node at the end of its track. Storyboard nodes
    /// expand into shot clips + dialogue subtitles + matched audio.
    static func appending(node: CanvasNode, project: Project,
                          to doc: TimelineDoc) -> TimelineDoc {
        if node.kind == .storyboard {
            return appendingStoryboard(node, project: project, to: doc)
        }
        guard let probe = clip(for: node, in: doc, start: 0),
              let track = doc.track(id: probe.trackID) else { return doc }
        var placed = probe
        placed.start = track.end
        return TimelineOps.addClip(doc, clip: placed)
    }

    /// Audio node that belongs to a shot: title mentions 镜头N, or its
    ///台词 matches the shot dialogue.
    static func audioNode(for shot: Shot, in project: Project) -> CanvasNode? {
        let audios = project.nodes.filter { $0.kind == .audio }
        // Exact 镜头N: "镜头1" must not match 镜头10/11/12.
        if let hit = audios.first(where: { node in
            let marker = "镜头\(shot.no)"
            guard let range = node.title.range(of: marker) else {
                return false
            }
            let rest = node.title[range.upperBound...]
            return rest.first?.isNumber != true
        }) { return hit }
        let dialogue = shot.dialogue.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !dialogue.isEmpty else { return nil }
        return audios.first {
            $0.prompt.trimmingCharacters(in: .whitespacesAndNewlines) == dialogue
                || $0.prompt.contains(dialogue)
        }
    }

    /// Shot clips for a storyboard starting at `offset`: linked video
    /// node when present, else linked image as a still, else a
    /// placeholder clip keeping the shot timing (export warns and
    /// skips it). Dialogue becomes subtitle clips; matched audio
    /// nodes land on 配音 at the shot start.
    static func appendingStoryboard(_ node: CanvasNode, project: Project,
                                    to doc: TimelineDoc) -> TimelineDoc {
        var out = doc
        // Start after every track this expansion writes to, so
        // appending onto an existing timeline never overlaps
        // subtitles / voice clips already there.
        var cursor = max(doc.firstTrack(kind: .video)?.end ?? 0,
                         doc.firstTrack(kind: .subtitle)?.end ?? 0,
                         doc.voiceTrack?.end ?? 0)
        for shot in node.shots.sorted(by: { $0.no < $1.no }) {
            let duration = Double(max(1, shot.duration))
            if let vidID = shot.videoNodeID,
               let vid = project.nodes.first(where: { $0.id == vidID }),
               let clip = clip(for: vid, in: out, start: cursor) {
                var placed = clip
                placed.duration = duration
                out = TimelineOps.addClip(out, clip: placed)
            } else if let imgID = shot.imageNodeID,
                      let img = project.nodes.first(where: { $0.id == imgID }),
                      let clip = clip(for: img, in: out, start: cursor) {
                var placed = clip
                placed.duration = duration
                out = TimelineOps.addClip(out, clip: placed)
            } else if let track = out.firstTrack(kind: .video) {
                out = TimelineOps.addClip(out, clip: TimelineClip(
                    trackID: track.id, nodeID: node.id,
                    title: "镜头\(shot.no) \(shot.visual)",
                    start: cursor, duration: duration))
            }
            let dialogue = shot.dialogue.trimmingCharacters(
                in: .whitespacesAndNewlines)
            if !dialogue.isEmpty,
               let subTrack = out.firstTrack(kind: .subtitle) {
                out = TimelineOps.addClip(out, clip: TimelineClip(
                    trackID: subTrack.id, nodeID: node.id,
                    title: "镜头\(shot.no) 台词", start: cursor,
                    duration: duration, text: dialogue))
            }
            if let audio = audioNode(for: shot, in: project),
               // One配音 node serves one shot; reuse would stack the
               // same voice over later shots.
               !out.tracks.flatMap({ $0.clips })
                   .contains(where: { $0.nodeID == audio.id }),
               var clip = clip(for: audio, in: out, start: cursor) {
                // Voice clip must not spill into the next shot.
                clip.duration = min(clip.duration, duration)
                out = TimelineOps.addClip(out, clip: clip)
            }
            cursor += duration
        }
        return out
    }

    /// 一键粗剪: rebuild the whole timeline from the project.
    /// Storyboard shots win; without a storyboard, video nodes in
    /// canvas order (top-to-bottom, then left-to-right), then image
    /// stills if there are no videos. Dialogue subtitles and matched
    /// audio included; aspect from the first video/image node.
    static func roughCut(project: Project) -> TimelineDoc {
        var doc = TimelineDoc.default
        // Project画幅 wins; fall back to the first visual node.
        doc.aspectRatio = ParamCompat.sanitizeAspect(project.aspectRatio)
        let storyboards = project.nodes.filter {
            $0.kind == .storyboard && !$0.shots.isEmpty
        }
        if !storyboards.isEmpty {
            for sb in storyboards {
                doc = appendingStoryboard(sb, project: project, to: doc)
            }
            // Standalone配音 not matched to a shot still belongs in
            // the cut, appended after the matched voice clips.
            let usedAudio = Set(doc.tracks.flatMap { $0.clips }
                .compactMap { $0.nodeID })
            for node in project.nodes.filter({
                $0.kind == .audio && !usedAudio.contains($0.id)
            }).sorted(by: { ($0.y, $0.x) < ($1.y, $1.x) }) {
                doc = appending(node: node, project: project, to: doc)
            }
            return TimelineOps.sanitized(doc)
        }
        // Video + image stills together in canvas order; dropping
        // stills just because a video exists loses shots.
        let sources = project.nodes
            .filter { $0.kind == .video || $0.kind == .image }
            .sorted { ($0.y, $0.x) < ($1.y, $1.x) }
        for node in sources {
            doc = appending(node: node, project: project, to: doc)
        }
        // Standalone audio nodes line up sequentially on 配音.
        for node in project.nodes.filter({ $0.kind == .audio })
            .sorted(by: { ($0.y, $0.x) < ($1.y, $1.x) }) {
            doc = appending(node: node, project: project, to: doc)
        }
        return TimelineOps.sanitized(doc)
    }

    /// 从台词生成字幕: replace subtitle clips with dialogue timed to
    /// the video clips (shot order), keeping other tracks untouched.
    /// Falls back to sequential shot durations when the video track
    /// has no clips yet. (Real transcription is Phase 7 whisper.)
    static func subtitlesFromDialogue(project: Project,
                                      doc: TimelineDoc) -> TimelineDoc {
        var out = doc
        let hasDialogue = project.nodes
            .filter { $0.kind == .storyboard }
            .flatMap { $0.shots }
            .contains {
                !$0.dialogue.trimmingCharacters(
                    in: .whitespacesAndNewlines).isEmpty
            }
        // No dialogue: never wipe subtitles the user already has.
        guard hasDialogue,
              let subIndex = out.tracks.firstIndex(where: {
                  $0.kind == .subtitle
              }) else { return doc }
        let videoClips = out.firstTrack(kind: .video)?.sortedClips ?? []
        var subs: [TimelineClip] = []
        var cursor: Double = 0
        var clipIndex = 0
        for sb in project.nodes.filter({ $0.kind == .storyboard }) {
            for shot in sb.shots.sorted(by: { $0.no < $1.no }) {
                let dialogue = shot.dialogue.trimmingCharacters(
                    in: .whitespacesAndNewlines)
                let start: Double
                let duration: Double
                if clipIndex < videoClips.count {
                    start = videoClips[clipIndex].start
                    duration = videoClips[clipIndex].duration
                } else {
                    start = cursor
                    duration = Double(max(1, shot.duration))
                }
                cursor = start + duration
                clipIndex += 1
                guard !dialogue.isEmpty else { continue }
                subs.append(TimelineClip(
                    trackID: out.tracks[subIndex].id, nodeID: sb.id,
                    title: "镜头\(shot.no) 台词", start: start,
                    duration: duration, text: dialogue))
            }
        }
        out.tracks[subIndex].clips = subs
        // Other subtitle tracks would duplicate every cue in
        // SRT/VTT/burn-in; dialogue subtitles own the subtitle role.
        for ti in out.tracks.indices
        where ti != subIndex && out.tracks[ti].kind == .subtitle {
            out.tracks[ti].clips = []
        }
        return TimelineOps.sanitized(out)
    }
}
