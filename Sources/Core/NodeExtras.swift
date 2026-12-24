import Foundation
#if canImport(Compression)
import Compression
#endif

/// Phase 2 pure logic: storyboard shots, subject cards + @references,
/// script import (txt/md/docx), batch queue math, group containment.
/// Foundation only (Compression is a system framework, used solely to
/// inflate docx entries) so CI self-tests compile and exercise all of
/// it before every IPA build. No SwiftUI / AVFoundation here.

// MARK: - Storyboard shot

struct Shot: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var no: Int = 1
    var visual: String = ""
    var dialogue: String = ""
    var imagePrompt: String = ""
    var videoPrompt: String = ""
    var duration: Int = 6
    var subjectRefs: String = ""
    var imageNodeID: UUID? = nil
    var videoNodeID: UUID? = nil
    var status: String = "idle"   // idle / queued / running / done / failed

    init(id: UUID = UUID(), no: Int = 1, visual: String = "",
         dialogue: String = "", imagePrompt: String = "",
         videoPrompt: String = "", duration: Int = 6,
         subjectRefs: String = "", imageNodeID: UUID? = nil,
         videoNodeID: UUID? = nil, status: String = "idle") {
        self.id = id; self.no = no; self.visual = visual
        self.dialogue = dialogue; self.imagePrompt = imagePrompt
        self.videoPrompt = videoPrompt; self.duration = duration
        self.subjectRefs = subjectRefs; self.imageNodeID = imageNodeID
        self.videoNodeID = videoNodeID; self.status = status
    }

    private enum CodingKeys: String, CodingKey {
        case id, no, visual, dialogue, imagePrompt, videoPrompt, duration
        case subjectRefs, imageNodeID, videoNodeID, status
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil ?? UUID()
        no = (try? c.decodeIfPresent(Int.self, forKey: .no)) ?? nil ?? 1
        visual = (try? c.decodeIfPresent(String.self, forKey: .visual)) ?? nil ?? ""
        dialogue = (try? c.decodeIfPresent(String.self, forKey: .dialogue)) ?? nil ?? ""
        imagePrompt = (try? c.decodeIfPresent(String.self, forKey: .imagePrompt)) ?? nil ?? ""
        videoPrompt = (try? c.decodeIfPresent(String.self, forKey: .videoPrompt)) ?? nil ?? ""
        duration = (try? c.decodeIfPresent(Int.self, forKey: .duration)) ?? nil ?? 6
        subjectRefs = (try? c.decodeIfPresent(String.self, forKey: .subjectRefs)) ?? nil ?? ""
        imageNodeID = (try? c.decodeIfPresent(UUID.self, forKey: .imageNodeID)) ?? nil
        videoNodeID = (try? c.decodeIfPresent(UUID.self, forKey: .videoNodeID)) ?? nil
        status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? nil ?? "idle"
    }
}

enum ShotOps {
    static func renumber(_ shots: [Shot]) -> [Shot] {
        shots.enumerated().map { i, s in var m = s; m.no = i + 1; return m }
    }
    static func add(_ shots: [Shot], shot: Shot = Shot()) -> [Shot] {
        renumber(shots + [shot])
    }
    static func delete(_ shots: [Shot], at index: Int) -> [Shot] {
        guard shots.indices.contains(index) else { return renumber(shots) }
        var out = shots; out.remove(at: index)
        return renumber(out)
    }
    static func delete(_ shots: [Shot], id: UUID) -> [Shot] {
        renumber(shots.filter { $0.id != id })
    }
    /// Move semantics match SwiftUI List onMove (destination is the
    /// index the row would land before removal adjustments).
    static func move(_ shots: [Shot], from source: Int, to destination: Int) -> [Shot] {
        guard shots.indices.contains(source),
              destination >= 0, destination <= shots.count else { return renumber(shots) }
        var out = shots
        let item = out.remove(at: source)
        let target = destination > source ? destination - 1 : destination
        out.insert(item, at: max(0, min(out.count, target)))
        return renumber(out)
    }
    static func totalDuration(_ shots: [Shot]) -> Int {
        shots.reduce(0) { $0 + max(0, $1.duration) }
    }

    /// A shot has TWO generation states (首帧 and 视频); the single
    /// legacy `status` field mirrors whichever ran last, so a finished
    /// first frame looks "failed/queued" again once the video starts.
    /// Derive each kind's truth from its linked node's status instead.
    /// `nodeStatus` is the linked node's GenStatus raw value, nil when
    /// no node is linked yet.
    static func kindStatus(linked: Bool, nodeStatus: String?,
                           legacy: String) -> String {
        if let nodeStatus { return nodeStatus }
        if linked { return legacy }
        return "idle"
    }

    /// Can this shot's kind actually generate? Mirrors
    /// Generation.prepareShotNode's prompt fallback (kind prompt, else
    /// visual) so the UI can disable/warn instead of queueing a node
    /// that is guaranteed to fail on an empty prompt.
    static func canGenerate(_ shot: Shot, kind: String) -> Bool {
        let prompt = kind == "image" ? shot.imagePrompt : shot.videoPrompt
        return !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !shot.visual.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Parse the AI拆镜 JSON: {"shots":[...]} / {"scenes":[...]} / bare array.
enum StoryboardShotsParser {
    static func parse(_ text: String) -> [Shot]? {
        var rawList: [[String: Any]]? = nil
        if let start = text.firstIndex(of: "{"),
           let end = text.lastIndex(of: "}"),
           let data = String(text[start...end]).data(using: .utf8),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            rawList = (obj["shots"] as? [[String: Any]])
                ?? (obj["scenes"] as? [[String: Any]])
        }
        if rawList == nil,
           let start = text.firstIndex(of: "["),
           let end = text.lastIndex(of: "]"),
           let data = String(text[start...end]).data(using: .utf8) {
            rawList = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
        }
        guard let list = rawList, !list.isEmpty else { return nil }
        let shots = list.enumerated().map { i, d in shot(from: d, index: i) }
        return ShotOps.renumber(shots)
    }

    static func shot(from d: [String: Any], index: Int) -> Shot {
        func str(_ keys: [String]) -> String {
            for k in keys {
                if let v = d[k] as? String,
                   !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return v.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            return ""
        }
        var refs = str(["subjectRefs", "subject_refs", "subjects", "subject"])
        if refs.isEmpty, let arr = d["subjects"] as? [Any] {
            refs = arr.compactMap { $0 as? String }
                .map { $0.hasPrefix("@") ? $0 : "@\($0)" }
                .joined(separator: " ")
        }
        let dur = (d["duration"] as? NSNumber)?.intValue
            ?? Int(str(["duration"])) ?? 6
        return Shot(
            no: index + 1,
            visual: str(["visual", "title", "scene", "description", "画面"]),
            dialogue: str(["dialogue", "line", "台词"]),
            imagePrompt: str(["image_prompt", "imagePrompt", "image"]),
            videoPrompt: str(["video_prompt", "videoPrompt", "video"]),
            duration: max(4, min(15, dur)),
            subjectRefs: refs)
    }
}

// MARK: - Subject cards + @references

struct SubjectCard: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String = ""
    var kind: String = "角色"      // 角色 / 场景 / 道具
    var desc: String = ""
    var refFiles: [String] = []   // filenames in Documents/refs, max 8
    var version: Int = 1
    var locked: Bool = false

    static let kinds = ["角色", "场景", "道具"]
    static let maxRefFiles = 8

    init(id: UUID = UUID(), name: String = "", kind: String = "角色",
         desc: String = "", refFiles: [String] = [],
         version: Int = 1, locked: Bool = false) {
        self.id = id; self.name = name; self.kind = kind; self.desc = desc
        self.refFiles = Array(refFiles.prefix(Self.maxRefFiles))
        self.version = version; self.locked = locked
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, desc, refFiles, version, locked
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil ?? UUID()
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil ?? ""
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? nil ?? "角色"
        desc = (try? c.decodeIfPresent(String.self, forKey: .desc)) ?? nil ?? ""
        refFiles = Array(((try? c.decodeIfPresent([String].self, forKey: .refFiles)) ?? nil ?? [])
            .prefix(Self.maxRefFiles))
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? nil ?? 1
        locked = (try? c.decodeIfPresent(Bool.self, forKey: .locked)) ?? nil ?? false
    }
}

enum SubjectRef {
    private static let terminators: Set<Character> = [
        " ", "\t", "\n", "\r", "@", "，", "。", "；", "：", "、", "！", "？",
        ",", ".", ";", ":", "!", "?", "(", ")", "[", "]", "{", "}",
        "<", ">", "《", "》", "「", "」", "『", "』", "\"", "'", "“", "”",
        "‘", "’", "|", "/", "\\", "…", "—", "·",
    ]

    /// @名字 tokens in a prompt. Supports @「名字」 for names that would
    /// otherwise run into following text. Deduped, order preserved.
    static func names(in prompt: String) -> [String] {
        var out: [String] = []
        let chars = Array(prompt)
        var i = 0
        while i < chars.count {
            guard chars[i] == "@" else { i += 1; continue }
            i += 1
            var name = ""
            if i < chars.count && chars[i] == "「" {
                i += 1
                while i < chars.count && chars[i] != "」" {
                    name.append(chars[i]); i += 1
                }
                if i < chars.count { i += 1 }   // consume 」
            } else {
                while i < chars.count && !terminators.contains(chars[i]) {
                    name.append(chars[i]); i += 1
                }
            }
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty && !out.contains(trimmed) { out.append(trimmed) }
        }
        return out
    }

    /// @名字 tokens resolved against the known card names by longest
    /// prefix match. Chinese prompts have no word boundaries: in
    /// "@少年走来" the bare token scan reads the name as 少年走来 and
    /// injection silently misses the 少年 card. When a known card name
    /// is a prefix of the token, that card is what the user meant.
    /// Unknown tokens keep their scanned form so callers can warn.
    static func resolvedNames(in prompt: String,
                              subjects: [SubjectCard]) -> [String] {
        let known = subjects.map { $0.name }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .sorted { $0.count > $1.count }
        var out: [String] = []
        for token in names(in: prompt) {
            let hit = known.first { token == $0 || token.hasPrefix($0) }
            let name = hit ?? token
            if !out.contains(name) { out.append(name) }
        }
        return out
    }

    /// @名字 tokens that match no card — generation would silently
    /// skip them, so editors surface these instead.
    static func unresolvedNames(in prompt: String,
                                subjects: [SubjectCard]) -> [String] {
        let known = Set(subjects.map { $0.name })
        return resolvedNames(in: prompt, subjects: subjects)
            .filter { !known.contains($0) }
    }

    /// First unused "base", "base2", "base3"… so two cards never share
    /// an @名字 by accident (injection can only pick the first match).
    static func uniqueName(base: String, existing: [String]) -> String {
        let taken = Set(existing)
        if !taken.contains(base) { return base }
        var n = 2
        while taken.contains("\(base)\(n)") { n += 1 }
        return "\(base)\(n)"
    }

    /// Append 【主体设定】 lines for every @名字 that matches a subject
    /// card, and collect their reference image filenames. A locked
    /// card still injects — 定稿锁定 freezes editing, not use.
    static func inject(prompt: String, subjects: [SubjectCard])
        -> (prompt: String, refFiles: [String]) {
        let wanted = resolvedNames(in: prompt, subjects: subjects)
        guard !wanted.isEmpty else { return (prompt, []) }
        var lines: [String] = []
        var refs: [String] = []
        for name in wanted {
            guard let card = subjects.first(where: { $0.name == name }) else { continue }
            let desc = card.desc.trimmingCharacters(in: .whitespacesAndNewlines)
            lines.append(desc.isEmpty
                ? "- \(card.name)（\(card.kind)·v\(card.version)）"
                : "- \(card.name)（\(card.kind)·v\(card.version)）：\(desc)")
            for f in card.refFiles where !refs.contains(f) { refs.append(f) }
        }
        guard !lines.isEmpty else { return (prompt, refs) }
        return (prompt + "\n【主体设定】\n" + lines.joined(separator: "\n"), refs)
    }
}

// MARK: - Script import (txt / md / docx)

enum ScriptImport {
    /// Strip Markdown syntax down to readable plain text for AI拆镜.
    static func plainText(fromMarkdown md: String) -> String {
        var lines: [String] = []
        var inFence = false
        for rawLine in md.components(separatedBy: "\n") {
            var line = rawLine
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") { inFence.toggle(); continue }
            if inFence { lines.append(line); continue }
            if trimmed == "---" || trimmed == "***" || trimmed == "___" { continue }
            // Headings / blockquote / list markers
            line = replacing(line, pattern: "^\\s{0,3}#{1,6}\\s+", with: "")
            line = replacing(line, pattern: "^\\s*>\\s?", with: "")
            line = replacing(line, pattern: "^\\s*[-*+]\\s+", with: "")
            line = replacing(line, pattern: "^\\s*\\d+[.)]\\s+", with: "")
            // Images keep alt text, links keep link text
            line = replacing(line, pattern: "!\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1")
            line = replacing(line, pattern: "\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1")
            // Emphasis / code / strikethrough
            line = replacing(line, pattern: "(\\*\\*|__)(.+?)\\1", with: "$2")
            line = replacing(line, pattern: "(\\*|_)(.+?)\\1", with: "$2")
            line = replacing(line, pattern: "~~(.+?)~~", with: "$1")
            line = replacing(line, pattern: "`([^`]*)`", with: "$1")
            lines.append(line)
        }
        return lines.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func replacing(_ s: String, pattern: String, with template: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
        return re.stringByReplacingMatches(
            in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }

    /// Extract plain text from a .docx (zip containing word/document.xml).
    /// Stored entries are read directly; deflated entries go through the
    /// system Compression framework. Returns nil on anything unexpected —
    /// never crashes on a malformed file.
    static func docxText(from data: Data) -> String? {
        guard let xmlData = zipEntry(named: "word/document.xml", in: data),
              let xml = String(data: xmlData, encoding: .utf8) else { return nil }
        return textFromDocumentXML(xml)
    }

    /// word/document.xml -> text: paragraph ends become newlines,
    /// tabs/breaks become tab/newline, all other tags are dropped.
    static func textFromDocumentXML(_ xml: String) -> String {
        var s = xml
        s = replacing(s, pattern: "</w:p>", with: "\n")
        s = replacing(s, pattern: "<w:br[^>]*/>", with: "\n")
        s = replacing(s, pattern: "<w:tab[^>]*/>", with: "\t")
        s = replacing(s, pattern: "<[^>]+>", with: "")
        s = s.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
        // Collapse 3+ blank lines, trim edges.
        s = replacing(s, pattern: "\n{3,}", with: "\n\n")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // Minimal zip reader: central directory first (sizes are reliable
    // there even when local headers use data descriptors), local-header
    // scan as fallback.
    static func zipEntry(named name: String, in data: Data) -> Data? {
        let bytes = [UInt8](data)
        func u16(_ off: Int) -> Int? {
            guard off >= 0, off + 2 <= bytes.count else { return nil }
            return Int(bytes[off]) | (Int(bytes[off + 1]) << 8)
        }
        func u32(_ off: Int) -> Int? {
            guard off >= 0, off + 4 <= bytes.count else { return nil }
            return Int(bytes[off]) | (Int(bytes[off + 1]) << 8)
                | (Int(bytes[off + 2]) << 16) | (Int(bytes[off + 3]) << 24)
        }
        func sig(_ off: Int, _ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) -> Bool {
            off >= 0 && off + 4 <= bytes.count
                && bytes[off] == a && bytes[off + 1] == b
                && bytes[off + 2] == c && bytes[off + 3] == d
        }
        // Extract + inflate given the local header offset and sizes.
        func extract(localOffset: Int, method: Int,
                     compressedSize: Int, uncompressedSize: Int) -> Data? {
            guard sig(localOffset, 0x50, 0x4B, 0x03, 0x04),
                  let nameLen = u16(localOffset + 26),
                  let extraLen = u16(localOffset + 28) else { return nil }
            let start = localOffset + 30 + nameLen + extraLen
            guard start >= 0, compressedSize >= 0,
                  start + compressedSize <= bytes.count else { return nil }
            let payload = Data(bytes[start..<(start + compressedSize)])
            switch method {
            case 0: return payload
            case 8: return inflate(payload, expectedSize: uncompressedSize)
            default: return nil
            }
        }

        // Central directory: find End Of Central Directory record.
        if bytes.count >= 22 {
            var eocd: Int? = nil
            var i = bytes.count - 22
            let floor = max(0, bytes.count - 22 - 65536)
            while i >= floor {
                if sig(i, 0x50, 0x4B, 0x05, 0x06) { eocd = i; break }
                i -= 1
            }
            if let eocd, let cdOffset = u32(eocd + 16), let count = u16(eocd + 10) {
                var off = cdOffset
                for _ in 0..<count {
                    guard sig(off, 0x50, 0x4B, 0x01, 0x02),
                          let method = u16(off + 10),
                          let compSize = u32(off + 20),
                          let uncompSize = u32(off + 24),
                          let nameLen = u16(off + 28),
                          let extraLen = u16(off + 30),
                          let commentLen = u16(off + 32),
                          let localOffset = u32(off + 42),
                          off + 46 + nameLen <= bytes.count else { break }
                    let entryName = String(
                        bytes: bytes[(off + 46)..<(off + 46 + nameLen)],
                        encoding: .utf8) ?? ""
                    if entryName == name {
                        return extract(localOffset: localOffset, method: method,
                                       compressedSize: compSize,
                                       uncompressedSize: uncompSize)
                    }
                    off += 46 + nameLen + extraLen + commentLen
                }
            }
        }

        // Fallback: scan local file headers in order.
        var off = 0
        while sig(off, 0x50, 0x4B, 0x03, 0x04) {
            guard let method = u16(off + 8),
                  let compSize = u32(off + 18),
                  let uncompSize = u32(off + 22),
                  let nameLen = u16(off + 26),
                  let extraLen = u16(off + 28),
                  off + 30 + nameLen <= bytes.count else { return nil }
            let entryName = String(
                bytes: bytes[(off + 30)..<(off + 30 + nameLen)],
                encoding: .utf8) ?? ""
            if entryName == name {
                return extract(localOffset: off, method: method,
                               compressedSize: compSize,
                               uncompressedSize: uncompSize)
            }
            // Sizes of 0 with a data descriptor make further scanning
            // unreliable; stop rather than guess.
            if compSize == 0 { return nil }
            off += 30 + nameLen + extraLen + compSize
        }
        return nil
    }

    private static func inflate(_ payload: Data, expectedSize: Int) -> Data? {
        #if canImport(Compression)
        guard !payload.isEmpty else { return nil }
        var capacity = max(expectedSize, payload.count * 4, 65536)
        for _ in 0..<4 {
            var dst = [UInt8](repeating: 0, count: capacity)
            var src = [UInt8](payload)
            let written = compression_decode_buffer(
                &dst, capacity, &src, src.count, nil, COMPRESSION_ZLIB)
            if written > 0 {
                if expectedSize == 0 || written == expectedSize || written < capacity {
                    return Data(dst.prefix(written))
                }
            }
            capacity *= 4
            if capacity > 64 * 1024 * 1024 { return nil }
        }
        return nil
        #else
        return nil
        #endif
    }
}

// MARK: - Batch queue math

struct BatchItem: Identifiable, Equatable {
    var id: UUID
    var kind: String = ""        // NodeKind raw value
    var status: String = "queued" // queued / running / done / failed / cancelled
    var projectID: UUID? = nil
    init(id: UUID, kind: String = "", status: String = "queued",
         projectID: UUID? = nil) {
        self.id = id; self.kind = kind; self.status = status
        self.projectID = projectID
    }
}

/// Snapshot the canvas batch bar renders.
struct BatchSummary: Equatable {
    var projectID: UUID? = nil
    var total: Int = 0
    var done: Int = 0
    var failed: Int = 0
    var running: Int = 0
    var queued: Int = 0
    var cancelled: Int = 0
    var failedNodeIDs: [UUID] = []
    var isActive: Bool { running > 0 || queued > 0 }
    /// Items that reached a terminal state. Progress must count
    /// cancelled too, or a cancelled batch's bar never fills and the
    /// counts never add up to the total the user was shown.
    var settled: Int { done + failed + cancelled }
}

enum BatchLogic {
    static let defaultLimit = 3

    /// One entry per node id (first wins). The queue is keyed by node;
    /// a duplicated id would double-count progress and could start
    /// the same node twice.
    static func deduped(_ items: [BatchItem]) -> [BatchItem] {
        var seen: Set<UUID> = []
        return items.filter { seen.insert($0.id).inserted }
    }

    /// Queued items that may start now, in queue order.
    static func nextRunnable(items: [BatchItem], runningCount: Int,
                             limit: Int = defaultLimit) -> [UUID] {
        let slots = max(0, limit - runningCount)
        guard slots > 0 else { return [] }
        return Array(deduped(items).filter { $0.status == "queued" }
            .prefix(slots).map { $0.id })
    }

    static func progress(items: [BatchItem])
        -> (done: Int, total: Int, failed: Int) {
        let items = deduped(items)
        return (done: items.filter { $0.status == "done" }.count,
                total: items.count,
                failed: items.filter { $0.status == "failed" }.count)
    }

    static func summary(projectID: UUID?, items: [BatchItem]) -> BatchSummary {
        let items = deduped(items)
        return BatchSummary(
            projectID: projectID,
            total: items.count,
            done: items.filter { $0.status == "done" }.count,
            failed: items.filter { $0.status == "failed" }.count,
            running: items.filter { $0.status == "running" }.count,
            queued: items.filter { $0.status == "queued" }.count,
            cancelled: items.filter { $0.status == "cancelled" }.count,
            failedNodeIDs: items.filter { $0.status == "failed" }.map { $0.id })
    }
}

// MARK: - Group containment

enum GroupLogic {
    /// A node belongs to a group when the node's center sits inside the
    /// group's frame. Node size defaults match CanvasMath.nodeW/nodeH.
    static func containsCenter(groupX: Double, groupY: Double,
                               groupW: Double, groupH: Double,
                               nodeX: Double, nodeY: Double,
                               nodeW: Double = 210, nodeH: Double = 250) -> Bool {
        let cx = nodeX + nodeW / 2, cy = nodeY + nodeH / 2
        return cx >= groupX && cx <= groupX + groupW
            && cy >= groupY && cy <= groupY + groupH
    }

    /// All descendants of a group: direct members plus, for any member
    /// that is itself a group, that group's members recursively.
    /// Dragging an outer frame must carry the whole subtree or inner
    /// members stay behind while still claiming membership.
    /// `nodes` is (id, groupID) pairs for every node on the canvas.
    static func descendantIDs(of groupID: UUID,
                              nodes: [(id: UUID, groupID: UUID?)]) -> Set<UUID> {
        var out: Set<UUID> = []
        var frontier: [UUID] = [groupID]
        while let current = frontier.popLast() {
            for node in nodes where node.groupID == current {
                if out.insert(node.id).inserted {
                    frontier.append(node.id)
                }
            }
        }
        return out
    }
}

// MARK: - Node duplicate / parameter variant

enum NodeOps {
    /// Copy of a node for 复制. The copy keeps its group (desktop
    /// duplicates stay in the frame) and its finished result, but a
    /// copy of a queued/running node is idle — it is not generating.
    /// Storyboard shots get fresh ids and lose their generated-node
    /// links so two tables never claim the same generated node.
    static func duplicate(_ node: CanvasNode) -> CanvasNode {
        var copy = node
        copy.id = UUID()
        copy.title = node.title + " 副本"
        copy.x += 36; copy.y += 36
        copy.createdAt = Date()
        if copy.status == .running || copy.status == .queued {
            copy.status = .idle
            copy.progress = 0
            copy.errorMessage = nil
        }
        // A copy is a new node: it must be movable even if the
        // original is locked, and it owns no remote task to resume.
        copy.locked = false
        copy.genTaskID = nil
        copy.shots = node.shots.map { shot in
            var m = shot
            m.id = UUID(); m.imageNodeID = nil; m.videoNodeID = nil
            m.status = "idle"
            return m
        }
        return copy
    }

    /// 参数变体: same prompt/params, next seed, NO result carried over
    /// (the old result is not this variant's output). Image/video only
    /// in the UI; the transform itself is kind-agnostic.
    static func variant(_ node: CanvasNode) -> CanvasNode {
        var copy = duplicate(node)
        copy.title = node.title + " 变体"
        copy.seed = (node.seed ?? 0) + 1
        copy.status = .idle
        copy.progress = 0
        copy.errorMessage = nil
        copy.resultURL = nil
        copy.resultURLs = []
        copy.historyURLs = []
        copy.localResultFile = nil
        copy.audioFile = nil
        copy.genModel = nil
        copy.genChannel = nil
        copy.genAt = nil
        return copy
    }
}

// MARK: - Voice / emotion presets (audio nodes)

enum VoicePreset {
    static let voices = ["默认", "女声", "男声", "童声"]
    static let emotions = ["自然", "开心", "悲伤", "愤怒", "平静", "激动"]

    /// Voice name sent to a remote /audio/speech endpoint when the user
    /// has configured an audio model. On-device TTS maps presets in
    /// Speech.swift instead (the muse proxy has no audio model).
    static func apiVoice(for preset: String) -> String {
        switch preset {
        case "女声": return "nova"
        case "男声": return "onyx"
        case "童声": return "shimmer"
        default: return "alloy"
        }
    }
}
