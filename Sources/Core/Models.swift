import Foundation

enum NodeKind: String, Codable, CaseIterable {
    case text, image, video, storyboard, audio, subject, markdown, group, director

    var label: String {
        switch self {
        case .text: return "文字"
        case .image: return "图片"
        case .video: return "视频"
        case .storyboard: return "分镜脚本"
        case .audio: return "音频"
        case .subject: return "主体卡"
        case .markdown: return "Markdown"
        case .group: return "分组"
        case .director: return "导演台"
        }
    }
    var icon: String {
        switch self {
        case .text: return "text.alignleft"
        case .image: return "photo"
        case .video: return "film"
        case .storyboard: return "list.bullet.rectangle"
        case .audio: return "waveform"
        case .subject: return "person.crop.rectangle"
        case .markdown: return "doc.richtext"
        case .group: return "square.dashed"
        case .director: return "cube.transparent"
        }
    }
    /// Only these kinds have a 生成 action (image / video / audio TTS).
    var isGeneratable: Bool {
        self == .image || self == .video || self == .audio
    }
}

enum GenStatus: String, Codable {
    case idle, queued, running, done, failed
    var label: String {
        switch self {
        case .idle: return "未生成"
        case .queued: return "排队中"
        case .running: return "生成中"
        case .done: return "已完成"
        case .failed: return "失败"
        }
    }
}

struct CanvasNode: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var kind: NodeKind
    var title: String
    var prompt: String = ""
    var x: Double
    var y: Double
    var aspectRatio: String = "9:16"
    var duration: Int = 6
    var generateAudio: Bool = true
    var status: GenStatus = .idle
    var progress: Int = 0
    var resultURL: String? = nil
    var errorMessage: String? = nil
    var referenceFile: String? = nil   // filename in Documents/refs
    var createdAt: Date = Date()
    // Phase 2 fields (all defaulted; old projects.json decodes via the
    // custom init below)
    var shots: [Shot] = []             // storyboard
    var scriptText: String = ""        // storyboard imported script
    var subjectID: UUID? = nil         // subject node -> SubjectCard
    var groupID: UUID? = nil           // member -> group node
    var collapsed: Bool = false        // group
    var groupW: Double = 520           // group frame size
    var groupH: Double = 420
    var voice: String = "默认"          // audio TTS preset
    var speed: Double = 1.0            // audio TTS speed 0.5-2
    var emotion: String = "自然"        // audio TTS emotion preset
    var audioFile: String? = nil       // audio result, filename in Documents/refs
    // Phase 4 generation parameters (all defaulted; old projects.json
    // decodes via the custom init below). Sanitized by ParamCompat.
    var imageSize: String = "2K"       // 0.5K/1K/2K/4K/8K
    var count: Int = 1                 // images per generation, 1-9
    var seed: Int? = nil               // nil = random
    var negativePrompt: String = ""
    var referenceMode: String = "reference"  // none/reference/first_frame/last_frame/first_last/full
    var lastFrameFile: String? = nil   // filename in Documents/refs
    var cameraMove: String = ""        // 固定/推近/拉远/左摇/右摇/环绕/升降
    var focalLength: String = ""       // free text, e.g. "35mm f/1.8"
    var resultURLs: [String] = []      // extra results when count > 1
    // Phase 5 fields (defaulted; old projects.json decodes below)
    var favorite: Bool = false
    var historyURLs: [String] = []     // previous primary results, newest last
    var localResultFile: String? = nil // media-tool output, filename in Documents/refs; wins over resultURL for display
    // Phase 7 director node: DirectorScene JSON (Director.swift).
    var directorJSON: String = ""
    // 2.1.0 parity: desktop 锁定位置 (lock position/size) + generation
    // provenance. All defaulted; old projects.json decodes below.
    var locked: Bool = false
    var genModel: String? = nil     // model that produced current result
    var genChannel: String? = nil   // channel name at submit time
    var genTaskID: String? = nil    // remote task id (resume after kill)
    var genAt: Date? = nil          // submit/complete time of last gen

    init(id: UUID = UUID(), kind: NodeKind, title: String,
         prompt: String = "", x: Double, y: Double,
         aspectRatio: String = "9:16", duration: Int = 6,
         generateAudio: Bool = true, status: GenStatus = .idle,
         progress: Int = 0, resultURL: String? = nil,
         errorMessage: String? = nil, referenceFile: String? = nil,
         createdAt: Date = Date(), shots: [Shot] = [],
         scriptText: String = "", subjectID: UUID? = nil,
         groupID: UUID? = nil, collapsed: Bool = false,
         groupW: Double = 520, groupH: Double = 420,
         voice: String = "默认", speed: Double = 1.0,
         emotion: String = "自然", audioFile: String? = nil,
         imageSize: String = "2K", count: Int = 1, seed: Int? = nil,
         negativePrompt: String = "",
         referenceMode: String = "reference",
         lastFrameFile: String? = nil, cameraMove: String = "",
         focalLength: String = "", resultURLs: [String] = [],
         favorite: Bool = false, historyURLs: [String] = [],
         localResultFile: String? = nil, directorJSON: String = "",
         locked: Bool = false, genModel: String? = nil,
         genChannel: String? = nil, genTaskID: String? = nil,
         genAt: Date? = nil) {
        self.id = id; self.kind = kind; self.title = title
        self.prompt = prompt; self.x = x; self.y = y
        self.aspectRatio = aspectRatio; self.duration = duration
        self.generateAudio = generateAudio; self.status = status
        self.progress = progress; self.resultURL = resultURL
        self.errorMessage = errorMessage; self.referenceFile = referenceFile
        self.createdAt = createdAt; self.shots = shots
        self.scriptText = scriptText; self.subjectID = subjectID
        self.groupID = groupID; self.collapsed = collapsed
        self.groupW = groupW; self.groupH = groupH
        self.voice = voice; self.speed = speed
        self.emotion = emotion; self.audioFile = audioFile
        self.imageSize = ParamCompat.sanitizeImageSize(imageSize)
        self.count = ParamCompat.clampCount(count)
        self.seed = seed
        self.negativePrompt = negativePrompt
        self.referenceMode = ParamCompat.sanitizeReferenceMode(referenceMode)
        self.lastFrameFile = lastFrameFile
        self.cameraMove = ParamCompat.sanitizeCameraMove(cameraMove)
        self.focalLength = focalLength
        self.resultURLs = resultURLs
        self.favorite = favorite
        self.historyURLs = historyURLs
        self.localResultFile = localResultFile
        self.directorJSON = directorJSON
        self.locked = locked
        self.genModel = genModel
        self.genChannel = genChannel
        self.genTaskID = genTaskID
        self.genAt = genAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, prompt, x, y, aspectRatio, duration
        case generateAudio, status, progress, resultURL, errorMessage
        case referenceFile, createdAt, shots, scriptText, subjectID
        case groupID, collapsed, groupW, groupH, voice, speed, emotion
        case audioFile, imageSize, count, seed, negativePrompt
        case referenceMode, lastFrameFile, cameraMove, focalLength
        case resultURLs, favorite, historyURLs, localResultFile
        case directorJSON, locked, genModel, genChannel, genTaskID, genAt
    }

    /// decodeIfPresent for every field so 1.1.0 projects.json (which has
    /// none of the Phase 2 keys) migrates losslessly, and a single bad
    /// field never nukes the whole project list.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil ?? UUID()
        kind = (try? c.decodeIfPresent(NodeKind.self, forKey: .kind)) ?? nil ?? .text
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? nil ?? ""
        prompt = (try? c.decodeIfPresent(String.self, forKey: .prompt)) ?? nil ?? ""
        x = (try? c.decodeIfPresent(Double.self, forKey: .x)) ?? nil ?? 40
        y = (try? c.decodeIfPresent(Double.self, forKey: .y)) ?? nil ?? 60
        aspectRatio = (try? c.decodeIfPresent(String.self, forKey: .aspectRatio)) ?? nil ?? "9:16"
        duration = (try? c.decodeIfPresent(Int.self, forKey: .duration)) ?? nil ?? 6
        generateAudio = (try? c.decodeIfPresent(Bool.self, forKey: .generateAudio)) ?? nil ?? true
        status = (try? c.decodeIfPresent(GenStatus.self, forKey: .status)) ?? nil ?? .idle
        progress = (try? c.decodeIfPresent(Int.self, forKey: .progress)) ?? nil ?? 0
        resultURL = (try? c.decodeIfPresent(String.self, forKey: .resultURL)) ?? nil
        errorMessage = (try? c.decodeIfPresent(String.self, forKey: .errorMessage)) ?? nil
        referenceFile = (try? c.decodeIfPresent(String.self, forKey: .referenceFile)) ?? nil
        createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? nil ?? Date()
        shots = (try? c.decodeIfPresent([Shot].self, forKey: .shots)) ?? nil ?? []
        scriptText = (try? c.decodeIfPresent(String.self, forKey: .scriptText)) ?? nil ?? ""
        subjectID = (try? c.decodeIfPresent(UUID.self, forKey: .subjectID)) ?? nil
        groupID = (try? c.decodeIfPresent(UUID.self, forKey: .groupID)) ?? nil
        collapsed = (try? c.decodeIfPresent(Bool.self, forKey: .collapsed)) ?? nil ?? false
        groupW = (try? c.decodeIfPresent(Double.self, forKey: .groupW)) ?? nil ?? 520
        groupH = (try? c.decodeIfPresent(Double.self, forKey: .groupH)) ?? nil ?? 420
        voice = (try? c.decodeIfPresent(String.self, forKey: .voice)) ?? nil ?? "默认"
        speed = (try? c.decodeIfPresent(Double.self, forKey: .speed)) ?? nil ?? 1.0
        emotion = (try? c.decodeIfPresent(String.self, forKey: .emotion)) ?? nil ?? "自然"
        audioFile = (try? c.decodeIfPresent(String.self, forKey: .audioFile)) ?? nil
        imageSize = ParamCompat.sanitizeImageSize(
            (try? c.decodeIfPresent(String.self, forKey: .imageSize)) ?? nil ?? "2K")
        count = ParamCompat.clampCount(
            (try? c.decodeIfPresent(Int.self, forKey: .count)) ?? nil ?? 1)
        seed = (try? c.decodeIfPresent(Int.self, forKey: .seed)) ?? nil
        negativePrompt = (try? c.decodeIfPresent(String.self, forKey: .negativePrompt)) ?? nil ?? ""
        referenceMode = ParamCompat.sanitizeReferenceMode(
            (try? c.decodeIfPresent(String.self, forKey: .referenceMode)) ?? nil ?? "reference")
        lastFrameFile = (try? c.decodeIfPresent(String.self, forKey: .lastFrameFile)) ?? nil
        cameraMove = ParamCompat.sanitizeCameraMove(
            (try? c.decodeIfPresent(String.self, forKey: .cameraMove)) ?? nil ?? "")
        focalLength = (try? c.decodeIfPresent(String.self, forKey: .focalLength)) ?? nil ?? ""
        resultURLs = (try? c.decodeIfPresent([String].self, forKey: .resultURLs)) ?? nil ?? []
        favorite = (try? c.decodeIfPresent(Bool.self, forKey: .favorite)) ?? nil ?? false
        historyURLs = (try? c.decodeIfPresent([String].self, forKey: .historyURLs)) ?? nil ?? []
        localResultFile = (try? c.decodeIfPresent(String.self, forKey: .localResultFile)) ?? nil
        directorJSON = (try? c.decodeIfPresent(String.self, forKey: .directorJSON)) ?? nil ?? ""
        locked = (try? c.decodeIfPresent(Bool.self, forKey: .locked)) ?? nil ?? false
        genModel = (try? c.decodeIfPresent(String.self, forKey: .genModel)) ?? nil
        genChannel = (try? c.decodeIfPresent(String.self, forKey: .genChannel)) ?? nil
        genTaskID = (try? c.decodeIfPresent(String.self, forKey: .genTaskID)) ?? nil
        genAt = (try? c.decodeIfPresent(Date.self, forKey: .genAt)) ?? nil
        // Numeric hygiene: NaN/inf/huge values from corrupt or
        // hand-edited JSON must never reach layout or the encoder
        // (JSONEncoder throws on non-finite doubles, which would
        // silently stop every future save).
        func finite(_ v: Double, _ fallback: Double,
                    _ lo: Double, _ hi: Double) -> Double {
            v.isFinite ? min(hi, max(lo, v)) : fallback
        }
        x = finite(x, 40, -100_000, 100_000)
        y = finite(y, 60, -100_000, 100_000)
        duration = min(120, max(1, duration))
        progress = min(100, max(0, progress))
        groupW = finite(groupW, 520, 80, 4000)
        groupH = finite(groupH, 420, 80, 4000)
        speed = finite(speed, 1, 0.5, 2)
        aspectRatio = ParamCompat.sanitizeAspect(aspectRatio)
        resultURLs = resultURLs.filter { !$0.isEmpty }
        historyURLs = Array(historyURLs.filter { !$0.isEmpty }.suffix(50))
        if let r = resultURL, r.isEmpty { resultURL = nil }
        if let g = genModel, g.isEmpty { genModel = nil }
        if let g = genChannel, g.isEmpty { genChannel = nil }
        if let g = genTaskID, g.isEmpty { genTaskID = nil }
        if let g = genAt { genAt = Project.clampDate(g) }
        createdAt = Project.clampDate(createdAt)
    }

    var hasResult: Bool {
        localResultFile != nil || resultURL != nil || audioFile != nil
    }

    /// True when a killed generation can resume polling its remote
    /// task instead of being marked interrupted (image/video only;
    /// audio TTS has no remote task id).
    var canResumeGeneration: Bool {
        (kind == .image || kind == .video)
            && (status == .queued || status == .running)
            && !(genTaskID ?? "").isEmpty
    }

    /// Real generation source for asset detail; nil when the result
    /// predates provenance recording (never fake it from the
    /// currently selected channel).
    var genSourceText: String? {
        guard let genModel, !genModel.isEmpty else { return nil }
        var parts = [genModel]
        if let genChannel, !genChannel.isEmpty {
            parts.append("渠道 \(genChannel)")
        }
        if let genTaskID, !genTaskID.isEmpty {
            parts.append("任务 \(genTaskID)")
        }
        return parts.joined(separator: " · ")
    }

    /// Every generated result URL (primary first, extras after).
    var allResultURLs: [String] {
        var urls: [String] = []
        if let resultURL, !resultURL.isEmpty { urls.append(resultURL) }
        for u in resultURLs where !u.isEmpty && !urls.contains(u) {
            urls.append(u)
        }
        return urls
    }
}

struct Connection: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var from: UUID
    var to: UUID

    init(id: UUID = UUID(), from: UUID, to: UUID) {
        self.id = id; self.from = from; self.to = to
    }
    private enum CodingKeys: String, CodingKey { case id, from, to }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil ?? UUID()
        from = (try? c.decodeIfPresent(UUID.self, forKey: .from)) ?? nil ?? UUID()
        to = (try? c.decodeIfPresent(UUID.self, forKey: .to)) ?? nil ?? UUID()
    }
}

struct Project: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var nodes: [CanvasNode] = []
    var connections: [Connection] = []
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var subjects: [SubjectCard] = []   // Phase 2 subject library
    var timeline: TimelineDoc = .default   // Phase 3 timeline
    var aspectRatio: String = "9:16"   // 2.0.2 project default 画幅

    init(id: UUID = UUID(), name: String, nodes: [CanvasNode] = [],
         connections: [Connection] = [], createdAt: Date = Date(),
         updatedAt: Date = Date(), subjects: [SubjectCard] = [],
         timeline: TimelineDoc = .default,
         aspectRatio: String = "9:16") {
        self.id = id; self.name = name; self.nodes = nodes
        self.connections = connections; self.createdAt = createdAt
        self.updatedAt = updatedAt; self.subjects = subjects
        self.timeline = timeline
        self.aspectRatio = ParamCompat.sanitizeAspect(aspectRatio)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, nodes, connections, createdAt, updatedAt, subjects
        case timeline, aspectRatio
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil ?? UUID()
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil ?? "未命名项目"
        nodes = (try? c.decodeIfPresent([CanvasNode].self, forKey: .nodes)) ?? nil ?? []
        connections = (try? c.decodeIfPresent([Connection].self, forKey: .connections)) ?? nil ?? []
        createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? nil ?? Date()
        updatedAt = (try? c.decodeIfPresent(Date.self, forKey: .updatedAt)) ?? nil ?? Date()
        subjects = (try? c.decodeIfPresent([SubjectCard].self, forKey: .subjects)) ?? nil ?? []
        timeline = (try? c.decodeIfPresent(TimelineDoc.self, forKey: .timeline))
            ?? nil ?? .default
        aspectRatio = ParamCompat.sanitizeAspect(
            (try? c.decodeIfPresent(String.self, forKey: .aspectRatio))
                ?? nil ?? timeline.aspectRatio)
    }

    var coverURL: String? {
        nodes.first(where: { $0.kind == .image && $0.resultURL != nil })?.resultURL
    }
    /// Local cover (refs filename) when no remote cover exists.
    var coverFile: String? {
        nodes.first(where: {
            $0.kind == .image
                && ($0.localResultFile != nil || $0.referenceFile != nil)
        }).flatMap { $0.localResultFile ?? $0.referenceFile }
    }

    static func clampDate(_ date: Date) -> Date {
        let t = date.timeIntervalSince1970
        guard t.isFinite else { return Date() }
        // 2000-01-01 ... 2100-01-01; iso8601 encoding of absurd
        // dates can fail and take the whole save down with it.
        return Date(timeIntervalSince1970: min(4_102_444_800,
                                               max(946_684_800, t)))
    }

    /// Whole-project hygiene for load/import/save: duplicate ids
    /// re-assigned (first occurrence keeps references), dangling
    /// connection/group/subject/shot/timeline references dropped,
    /// timeline sanitized, dates clamped. Idempotent.
    func sanitizedForPersistence() -> Project {
        var out = self
        let trimmedName = out.name.trimmingCharacters(
            in: .whitespacesAndNewlines)
        out.name = trimmedName.isEmpty ? "未命名项目" : trimmedName
        out.createdAt = Self.clampDate(out.createdAt)
        out.updatedAt = Self.clampDate(out.updatedAt)
        out.aspectRatio = ParamCompat.sanitizeAspect(out.aspectRatio)

        var seenSubjects = Set<UUID>()
        for i in out.subjects.indices {
            if seenSubjects.contains(out.subjects[i].id) {
                out.subjects[i].id = UUID()
            }
            seenSubjects.insert(out.subjects[i].id)
        }
        let subjectIDs = Set(out.subjects.map { $0.id })

        var seenNodes = Set<UUID>()
        for i in out.nodes.indices {
            if seenNodes.contains(out.nodes[i].id) {
                out.nodes[i].id = UUID()
            }
            seenNodes.insert(out.nodes[i].id)
        }
        let nodeIDs = Set(out.nodes.map { $0.id })
        let groupIDs = Set(out.nodes.filter { $0.kind == .group }
            .map { $0.id })
        for i in out.nodes.indices {
            if let gid = out.nodes[i].groupID,
               !groupIDs.contains(gid) || gid == out.nodes[i].id {
                out.nodes[i].groupID = nil
            }
            if let sid = out.nodes[i].subjectID,
               !subjectIDs.contains(sid) {
                out.nodes[i].subjectID = nil
            }
            for si in out.nodes[i].shots.indices {
                if let img = out.nodes[i].shots[si].imageNodeID,
                   !nodeIDs.contains(img) {
                    out.nodes[i].shots[si].imageNodeID = nil
                }
                if let vid = out.nodes[i].shots[si].videoNodeID,
                   !nodeIDs.contains(vid) {
                    out.nodes[i].shots[si].videoNodeID = nil
                }
            }
        }

        var seenConnections = Set<UUID>()
        var seenPairs = Set<String>()
        out.connections = out.connections.compactMap { conn in
            guard nodeIDs.contains(conn.from),
                  nodeIDs.contains(conn.to), conn.from != conn.to
            else { return nil }
            let pair = "\(conn.from)->\(conn.to)"
            guard !seenPairs.contains(pair) else { return nil }
            seenPairs.insert(pair)
            var c = conn
            if seenConnections.contains(c.id) { c.id = UUID() }
            seenConnections.insert(c.id)
            return c
        }

        var doc = TimelineOps.sanitized(out.timeline)
        for ti in doc.tracks.indices {
            for ci in doc.tracks[ti].clips.indices {
                if let nid = doc.tracks[ti].clips[ci].nodeID,
                   !nodeIDs.contains(nid) {
                    doc.tracks[ti].clips[ci].nodeID = nil
                }
            }
        }
        out.timeline = doc
        return out
    }
}

/// One step of the agent's visible plan checklist (plan_update tool).
struct PlanStep: Identifiable, Equatable {
    var id: UUID = UUID()
    var title: String
    var status: String = "pending"   // pending / running / done
}

/// A tool execution shown as a card in chat (running / done / failed).
struct ToolCard: Identifiable, Equatable {
    var id: String               // tool call id
    var toolName: String
    var label: String            // Chinese display label
    var summary: String
    var status: String = "running"   // running / done / failed / awaiting
}

struct ChatMessage: Identifiable, Equatable {
    var id: UUID = UUID()
    var role: String          // user / assistant / tool / plan / confirm
    var text: String
    var isStoryboardResult: Bool = false
    var isPlan: Bool = false   // assistant plan reply, confirmable
    var projectID: UUID? = nil
    var toolCard: ToolCard? = nil
    var planSteps: [PlanStep]? = nil
    /// 2.0.2 composer image attachments (filenames in Documents/refs).
    var attachmentFiles: [String] = []
}

enum AspectOption {
    /// Phase 4 extended set; single source of truth in ParamCompat.
    static let all = ParamCompat.aspectOptions
}
