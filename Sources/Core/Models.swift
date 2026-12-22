import Foundation

enum NodeKind: String, Codable, CaseIterable {
    case text, image, video
    var label: String { self == .text ? "文字" : (self == .image ? "图片" : "视频") }
    var icon: String { self == .text ? "text.alignleft" : (self == .image ? "photo" : "film") }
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
