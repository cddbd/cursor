import Foundation

enum NodeKind: String, Codable, CaseIterable {
    case text, image, video, storyboard, audio, subject, markdown, group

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
         emotion: String = "自然", audioFile: String? = nil) {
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
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, prompt, x, y, aspectRatio, duration
        case generateAudio, status, progress, resultURL, errorMessage
        case referenceFile, createdAt, shots, scriptText, subjectID
        case groupID, collapsed, groupW, groupH, voice, speed, emotion
        case audioFile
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
    }
}

struct Connection: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var from: UUID
    var to: UUID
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

    init(id: UUID = UUID(), name: String, nodes: [CanvasNode] = [],
         connections: [Connection] = [], createdAt: Date = Date(),
         updatedAt: Date = Date(), subjects: [SubjectCard] = [],
         timeline: TimelineDoc = .default) {
        self.id = id; self.name = name; self.nodes = nodes
        self.connections = connections; self.createdAt = createdAt
        self.updatedAt = updatedAt; self.subjects = subjects
        self.timeline = timeline
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, nodes, connections, createdAt, updatedAt, subjects
        case timeline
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
    }

    var coverURL: String? {
        nodes.first(where: { $0.kind == .image && $0.resultURL != nil })?.resultURL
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
}

enum AspectOption {
    static let all = ["9:16", "16:9", "1:1", "4:3", "3:4", "21:9"]
}
