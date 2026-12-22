import Foundation
import CoreGraphics

/// Assistant tooling (Phase 1): tool definitions, argument parsing,
/// execution against an in-memory workspace, and the agent-loop state
/// machine. Pure logic — no SwiftUI, no networking — so CI self-tests
/// (Tests/main.swift) exercise all of it before every IPA build.
/// AppStore bridges its live projects into AgentWorkspace, executes,
/// writes back, and triggers real generation for generate_* tools.

// MARK: - Tool call / response shapes (OpenAI-compatible)

struct ToolCallRequest: Equatable {
    var id: String
    var name: String
    var argumentsJSON: String
}

struct AgentResponse: Equatable {
    var text: String = ""
    var toolCalls: [ToolCallRequest] = []
}

struct ToolExecutionResult {
    var callID: String
    var name: String
    var ok: Bool
    var summary: String              // Chinese one-liner for the chat card
    var contentForModel: String      // JSON string fed back as role=tool
    var createdProjectID: UUID? = nil
    var generationProjectID: UUID? = nil   // set by generate_* on success
    var generationNodeID: UUID? = nil
    var planSteps: [PlanStep]? = nil       // set by plan_update
    var batchProjectID: UUID? = nil        // set by batch_generate
    var batchNodeIDs: [UUID] = []
    var exportProjectID: UUID? = nil       // set by export_timeline
}

// MARK: - Tool registry

enum AgentTools {
    static let allNames = ["inspect_canvas", "create_project", "create_node",
                           "update_node", "connect_nodes", "delete_node",
                           "generate_image", "generate_video",
                           "plan_update", "create_storyboard", "add_shot",
                           "update_shot", "create_subject", "batch_generate",
                           "inspect_timeline", "add_to_timeline",
                           "timeline_rough_cut", "export_timeline",
                           "quote_estimate"]

    /// Tools that spend generation quota or destroy work: they need the
    /// confirm gate (plan confirmation authorizes them for that plan;
    /// ad-hoc requests show an inline confirm card first).
    static let gatedNames: Set<String> = ["generate_image", "generate_video",
                                          "delete_node", "batch_generate",
                                          "export_timeline"]
    static func isGated(_ name: String) -> Bool { gatedNames.contains(name) }

    static func label(for name: String) -> String {
        switch name {
        case "inspect_canvas": return "查看画布"
        case "create_project": return "新建项目"
        case "create_node": return "新建节点"
        case "update_node": return "修改节点"
        case "connect_nodes": return "连接节点"
        case "delete_node": return "删除节点"
        case "generate_image": return "生成图片"
        case "generate_video": return "生成视频"
        case "plan_update": return "制作计划"
        case "quote_estimate": return "费用估算"
        case "create_storyboard": return "新建分镜表"
        case "add_shot": return "添加镜头"
        case "update_shot": return "修改镜头"
        case "create_subject": return "新建主体卡"
        case "batch_generate": return "批量生成"
        case "inspect_timeline": return "查看时间线"
        case "add_to_timeline": return "加入时间线"
        case "timeline_rough_cut": return "一键粗剪"
        case "export_timeline": return "导出成片"
        default: return name
        }
    }

    static func icon(for name: String) -> String {
        switch name {
        case "inspect_canvas": return "magnifyingglass"
        case "create_project": return "folder.badge.plus"
        case "create_node": return "plus.square.on.square"
        case "update_node": return "pencil"
        case "connect_nodes": return "link"
        case "delete_node": return "trash"
        case "generate_image": return "photo"
        case "generate_video": return "film"
        case "plan_update": return "list.bullet.clipboard"
        case "quote_estimate": return "yensign.circle"
        case "create_storyboard": return "list.bullet.rectangle"
        case "add_shot": return "plus.rectangle.on.rectangle"
        case "update_shot": return "pencil.and.list.clipboard"
        case "create_subject": return "person.crop.rectangle.badge.plus"
        case "batch_generate": return "square.stack.3d.up"
        case "inspect_timeline": return "timeline.selection"
        case "add_to_timeline": return "plus.rectangle.on.rectangle"
        case "timeline_rough_cut": return "scissors"
        case "export_timeline": return "film.stack"
        default: return "wrench.and.screwdriver"
        }
    }

    private static func tool(_ name: String, _ desc: String,
                             _ props: [String: [String: Any]],
                             required: [String] = []) -> [String: Any] {
        ["type": "function",
         "function": ["name": name, "description": desc,
                      "parameters": ["type": "object", "properties": props,
                                     "required": required] as [String: Any]] as [String: Any]]
    }
    private static func str(_ desc: String) -> [String: Any] {
        ["type": "string", "description": desc]
    }
    private static func int(_ desc: String) -> [String: Any] {
        ["type": "integer", "description": desc]
    }

    /// OpenAI-format tool definitions sent with every agent chat turn.
    static func definitions() -> [[String: Any]] {
        let nodeRef = str("节点引用：inspect_canvas 给出的短 id，或节点标题")
        return [
            tool("inspect_canvas",
                 "查看当前项目画布：节点（短 id/类型/标题/状态/提示词）和连线。改画布前先看一眼，不要编造节点。",
                 [:]),
            tool("create_project", "新建一个项目并切换为当前项目，后续节点建在里面。",
                 ["name": str("项目名（片名）")], required: ["name"]),
            tool("create_node",
                 "在当前项目新建节点，位置由 App 自动排版（分镜竖排），不要给坐标。图片节点是首帧，视频节点连在对应图片后面。",
                 ["kind": str("节点类型：text / image / video"),
                  "title": str("节点标题，如「镜头1 首帧」「镜头1 视频」"),
                  "prompt": str("提示词：图片写画面（人物/场景/光线/构图），视频写镜头运动与动作、声音"),
                  "aspect_ratio": str("画幅：9:16 / 16:9 / 1:1 / 4:3 / 3:4 / 21:9，默认 9:16"),
                  "duration": int("视频时长秒，4-15，默认 6")],
                 required: ["kind", "title", "prompt"]),
            tool("update_node", "修改已有节点的标题/提示词/画幅/时长，只传要改的字段。",
                 ["node": nodeRef,
                  "title": str("新标题"),
                  "prompt": str("新提示词"),
                  "aspect_ratio": str("新画幅"),
                  "duration": int("新时长秒，4-15")],
                 required: ["node"]),
            tool("connect_nodes", "把两个节点连起来（上游结果喂给下游，如首帧图→视频）。",
                 ["from": nodeRef, "to": nodeRef], required: ["from", "to"]),
            tool("delete_node", "删除一个节点和它的连线。不可恢复。",
                 ["node": nodeRef], required: ["node"]),
            tool("generate_image", "对一个图片节点触发生图（异步，画布上看进度）。",
                 ["node": nodeRef], required: ["node"]),
            tool("generate_video", "对一个视频节点触发生视频（异步，画布上看进度；上游首帧图会自动作参考）。",
                 ["node": nodeRef], required: ["node"]),
            tool("plan_update",
                 "发布/更新制作计划清单（≤12 步），用户在聊天里能看到进度。开始多步工作前先发计划，做完一步更新 completed。",
                 ["steps": ["type": "array", "description": "步骤标题数组",
                            "items": ["type": "string"]],
                  "completed": int("已完成步数，默认 0")],
                 required: ["steps"]),
            tool("create_storyboard",
                 "新建分镜脚本节点（镜头表）。可带 script 剧本文本和 shots 镜头数组；之后用 add_shot/update_shot 维护，用户在节点里逐镜或批量生成首帧/视频。",
                 ["title": str("分镜表标题，如「分镜脚本」"),
                  "script": str("剧本文本（可选）"),
                  "shots": ["type": "array",
                            "description": "镜头数组（可选），每项含 visual/dialogue/image_prompt/video_prompt/duration/subjects",
                            "items": ["type": "object"] as [String: Any]] as [String: Any]],
                 required: ["title"]),
            tool("add_shot", "给分镜脚本节点添加一个镜头。",
                 ["node": nodeRef,
                  "visual": str("画面描述"),
                  "dialogue": str("台词（可选）"),
                  "image_prompt": str("首帧图片提示词，可用 @主体名 引用主体卡"),
                  "video_prompt": str("视频提示词（镜头运动与动作）"),
                  "duration": int("时长秒，4-15，默认 6"),
                  "subjects": str("关联主体，如 @少年 @废墟街道（可选）")],
                 required: ["node", "visual"]),
            tool("update_shot", "修改分镜脚本里某个镜头，只传要改的字段。",
                 ["node": nodeRef,
                  "shot_no": int("镜号（从 1 开始）"),
                  "visual": str("新画面描述"),
                  "dialogue": str("新台词"),
                  "image_prompt": str("新首帧提示词"),
                  "video_prompt": str("新视频提示词"),
                  "duration": int("新时长秒，4-15"),
                  "subjects": str("新关联主体，如 @少年")],
                 required: ["node", "shot_no"]),
            tool("create_subject",
                 "新建主体卡（角色/场景/道具）并在画布上放一个主体节点。之后图片/视频提示词里用 @名字 引用，生成时自动注入主体设定和参考图。",
                 ["name": str("主体名，如「少年」「废墟街道」"),
                  "kind": str("类型：角色 / 场景 / 道具，默认角色"),
                  "desc": str("主体设定描述（外貌/服装/氛围等）")],
                 required: ["name"]),
            tool("batch_generate",
                 "批量生成当前项目里未生成的节点（并发上限 3，画布上看进度）。kind: image 只图 / video 只视频 / audio 只配音 / all 全部可生成节点。",
                 ["kind": str("image / video / audio / all，默认 all")]),
            tool("inspect_timeline",
                 "查看当前项目时间线：轨道、片段（标题/起止秒/倍速/转场）、总时长、画幅。剪辑/导出前先看一眼。",
                 [:]),
            tool("add_to_timeline",
                 "把节点加入时间线：视频/图片进主视频轨尾，音频进配音轨尾，分镜脚本节点逐镜展开并带台词字幕。all_shots=true 时把分镜全部镜头（或全部视频节点）按顺序加入。",
                 ["node": nodeRef,
                  "all_shots": ["type": "boolean",
                                "description": "true 时忽略 node，加入全部镜头/视频"] as [String: Any]]),
            tool("timeline_rough_cut",
                 "一键粗剪：用分镜镜头（或全部视频节点）重建整条时间线，台词自动变字幕、匹配配音进配音轨。会替换现有时间线。",
                 [:]),
            tool("export_timeline",
                 "把时间线导出成 MP4 成片（异步，进度和分享在时间线页面）。时间线为空时先 timeline_rough_cut。",
                 [:]),
            tool("quote_estimate",
                 "估算生成成本与耗时（估算值，非实际计费）。不传数量时按当前项目未生成的图片/视频节点数估算。",
                 ["images": int("要生成的图片张数"),
                  "videos": int("要生成的视频条数"),
                  "avg_video_seconds": int("平均每条视频时长秒，默认 6")]),
        ]
    }

    // MARK: Argument parsing

    struct ArgError: Error { var message: String }

    static func parseArguments(_ json: String) throws -> [String: Any] {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [:] }
        guard let data = trimmed.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { throw ArgError(message: "参数不是合法 JSON 对象：\(String(trimmed.prefix(80)))") }
        return obj
    }

    static func reqString(_ args: [String: Any], _ key: String) throws -> String {
        guard let v = args[key] as? String,
              !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw ArgError(message: "缺少必填参数 \(key)") }
        return v.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func optString(_ args: [String: Any], _ key: String) -> String? {
        guard let v = args[key] as? String else { return nil }
        let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
    static func optBool(_ args: [String: Any], _ key: String) -> Bool {
        if let b = args[key] as? Bool { return b }
        if let n = args[key] as? NSNumber { return n.boolValue }
        if let s = args[key] as? String {
            return ["true", "yes", "1"].contains(s.lowercased())
        }
        return false
    }
    static func optInt(_ args: [String: Any], _ key: String) -> Int? {
        if let n = args[key] as? NSNumber { return n.intValue }
        if let s = args[key] as? String, let n = Int(s) { return n }
        return nil
    }
    static func validAspect(_ raw: String?) throws -> String {
        guard let raw else { return "9:16" }
        let v = raw.replacingOccurrences(of: "：", with: ":")
            .trimmingCharacters(in: .whitespaces)
        guard AspectOption.all.contains(v) else {
            throw ArgError(message: "画幅 \(raw) 不支持，可选：\(AspectOption.all.joined(separator: " / "))")
        }
        return v
    }
    static func clampedDuration(_ raw: Int?) -> Int {
        max(4, min(15, raw ?? 6))
    }

    // MARK: Chat response parsing (fake-response testable)

    static func parseChatResponse(_ obj: [String: Any]) -> AgentResponse {
        let choices = obj["choices"] as? [[String: Any]] ?? []
        let message = choices.first?["message"] as? [String: Any] ?? [:]
        var text = ""
        if let s = message["content"] as? String { text = s }
        else if let parts = message["content"] as? [[String: Any]] {
            text = parts.compactMap { $0["text"] as? String }.joined()
        }
        var calls: [ToolCallRequest] = []
        for raw in (message["tool_calls"] as? [[String: Any]] ?? []) {
            let fn = raw["function"] as? [String: Any] ?? [:]
            guard let name = fn["name"] as? String, !name.isEmpty else { continue }
            let args: String
            if let s = fn["arguments"] as? String { args = s }
            else if let d = fn["arguments"],
                    let data = try? JSONSerialization.data(withJSONObject: d),
                    let s = String(data: data, encoding: .utf8) { args = s }
            else { args = "{}" }
            calls.append(ToolCallRequest(
                id: (raw["id"] as? String) ?? "call_\(UUID().uuidString.prefix(12))",
                name: name, argumentsJSON: args))
        }
        return AgentResponse(text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                             toolCalls: calls)
    }

    /// History continuation: assistant tool_calls turn + one role=tool
    /// message per result. The muse proxy flattens role=tool into a
    /// 【工具执行结果】 user turn (verified live 2026-12-22).
    static func appendingResults(to history: [[String: Any]],
                                 calls: [ToolCallRequest],
                                 results: [ToolExecutionResult]) -> [[String: Any]] {
        var out = history
        out.append(["role": "assistant", "content": "",
                    "tool_calls": calls.map {
                        ["id": $0.id, "type": "function",
                         "function": ["name": $0.name,
                                      "arguments": $0.argumentsJSON] as [String: Any]] as [String: Any]
                    }])
        for r in results {
            out.append(["role": "tool", "tool_call_id": r.callID,
                        "content": r.contentForModel])
        }
        return out
    }

    static func jsonString(_ obj: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(
                withJSONObject: obj, options: [.sortedKeys]),
              let s = String(data: data, encoding: .utf8) else { return "{}" }
        return s
    }
}

// MARK: - Quote estimate (stub math, always labeled 估算）

struct QuoteEstimate: Equatable {
    var images: Int
    var videos: Int
    var avgVideoSeconds: Int
    /// Rough per-unit costs, calibrated from live runs on the user's
    /// proxy (image ~30s, 4s video ~78s). Estimate only — the proxy
    /// does not expose real billing, so never present as actual price.
    var estimatedSeconds: Int { images * 30 + videos * (60 + avgVideoSeconds * 5) }
    var estimatedTokens: Int { images * 2000 + videos * avgVideoSeconds * 4000 }
    var summary: String {
        "估算：\(images) 张图 + \(videos) 条视频（均 \(avgVideoSeconds)s），"
            + "约 \(estimatedSeconds) 秒、约 \(estimatedTokens) tokens（估算值，非实际计费）"
    }
}

// MARK: - In-memory workspace execution

struct AgentWorkspace {
    var projects: [Project]
    var currentProjectID: UUID?

    var currentIndex: Int? {
        if let id = currentProjectID,
           let i = projects.firstIndex(where: { $0.id == id }) { return i }
        return projects.isEmpty ? nil : 0
    }

    static func shortID(_ id: UUID) -> String {
        String(id.uuidString.prefix(8))
    }

    /// Resolve a model-supplied node reference: full UUID, short-id
    /// prefix, exact title, then unique title substring.
    func resolveNode(_ ref: String, in project: Project) throws -> CanvasNode {
        let r = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        if let uuid = UUID(uuidString: r),
           let n = project.nodes.first(where: { $0.id == uuid }) { return n }
        if r.count >= 4 {
            let hits = project.nodes.filter {
                $0.id.uuidString.lowercased().hasPrefix(r.lowercased())
            }
            if hits.count == 1 { return hits[0] }
            if hits.count > 1 {
                throw AgentTools.ArgError(message: "短 id「\(r)」匹配多个节点，用完整标题区分")
            }
        }
        if let n = project.nodes.first(where: { $0.title == r }) { return n }
        let hits = project.nodes.filter { $0.title.contains(r) }
        if hits.count == 1 { return hits[0] }
        if hits.count > 1 {
            throw AgentTools.ArgError(
                message: "「\(r)」匹配多个节点（\(hits.map { $0.title }.joined(separator: "、"))），请用准确标题或短 id")
        }
        throw AgentTools.ArgError(
            message: "找不到节点「\(r)」。当前节点：\(project.nodes.map { "\($0.title)[\(Self.shortID($0.id))]" }.joined(separator: "、"))")
    }

    /// Deterministic storyboard layout, assigned by the app — never by
    /// model coordinates. Image column x=40, video x=300, text x=560,
    /// one row per scene; collisions (existing manual layout) shift down.
    static func nextPosition(kind: NodeKind, in project: Project) -> CGPoint {
        let sameKind = project.nodes.filter { $0.kind == kind }.count
        let x: Double
        switch kind {
        case .image, .storyboard, .group: x = 40
        case .video: x = 300
        case .text, .markdown, .subject: x = 560
        case .audio: x = 820
        }
        var y = 60 + Double(sameKind) * 300
        func collides(_ y: Double) -> Bool {
            project.nodes.contains {
                abs($0.x - x) < CanvasMath.nodeW + 20 && abs($0.y - y) < CanvasMath.nodeH + 20
            }
        }
        while collides(y) { y += 300 }
        return CGPoint(x: x, y: y)
    }

    private func nodeDict(_ n: CanvasNode) -> [String: Any] {
        var d: [String: Any] = [
            "id": Self.shortID(n.id), "kind": n.kind.rawValue, "title": n.title,
            "status": n.status.rawValue, "aspect_ratio": n.aspectRatio,
            "duration": n.duration,
            "prompt": String(n.prompt.prefix(160)),
            "has_result": n.resultURL != nil || n.audioFile != nil]
        if n.kind == .storyboard {
            d["shots"] = n.shots.map { shot in
                ["no": shot.no, "visual": String(shot.visual.prefix(80)),
                 "dialogue": String(shot.dialogue.prefix(60)),
                 "duration": shot.duration, "status": shot.status,
                 "subjects": shot.subjectRefs] as [String: Any]
            }
            d["script_chars"] = n.scriptText.count
        }
        if let sid = n.subjectID { d["subject_id"] = Self.shortID(sid) }
        if let gid = n.groupID { d["group_id"] = Self.shortID(gid) }
        if n.kind == .audio {
            d["voice"] = n.voice; d["emotion"] = n.emotion
            d["has_audio"] = n.audioFile != nil
        }
        return d
    }

    mutating func execute(_ call: ToolCallRequest) -> ToolExecutionResult {
        do {
            return try executeThrowing(call)
        } catch let e as AgentTools.ArgError {
            return ToolExecutionResult(
                callID: call.id, name: call.name, ok: false,
                summary: e.message,
                contentForModel: AgentTools.jsonString(
                    ["ok": false, "error": e.message]))
        } catch {
            let msg = error.localizedDescription
            return ToolExecutionResult(
                callID: call.id, name: call.name, ok: false, summary: msg,
                contentForModel: AgentTools.jsonString(
                    ["ok": false, "error": msg]))
        }
    }

    private mutating func requireCurrent() throws -> Int {
        guard let i = currentIndex else {
            throw AgentTools.ArgError(message: "还没有项目，先 create_project")
        }
        return i
    }

    private mutating func executeThrowing(_ call: ToolCallRequest) throws -> ToolExecutionResult {
        let args = try AgentTools.parseArguments(call.argumentsJSON)
        func done(_ summary: String, _ payload: [String: Any],
                  created: UUID? = nil, genProject: UUID? = nil,
                  genNode: UUID? = nil, plan: [PlanStep]? = nil,
                  batchProject: UUID? = nil,
                  batchNodes: [UUID] = [],
                  exportProject: UUID? = nil) -> ToolExecutionResult {
            var p = payload; p["ok"] = true
            return ToolExecutionResult(
                callID: call.id, name: call.name, ok: true, summary: summary,
                contentForModel: AgentTools.jsonString(p),
                createdProjectID: created, generationProjectID: genProject,
                generationNodeID: genNode, planSteps: plan,
                batchProjectID: batchProject, batchNodeIDs: batchNodes,
                exportProjectID: exportProject)
        }

        switch call.name {
        case "inspect_canvas":
            let i = try requireCurrent()
            let p = projects[i]
            let conns = p.connections.compactMap { c -> String? in
                guard let f = p.nodes.first(where: { $0.id == c.from }),
                      let t = p.nodes.first(where: { $0.id == c.to }) else { return nil }
                return "\(f.title) → \(t.title)"
            }
            return done("项目「\(p.name)」共 \(p.nodes.count) 个节点、\(conns.count) 条连线、\(p.subjects.count) 个主体",
                        ["project": p.name,
                         "nodes": p.nodes.map { nodeDict($0) },
                         "connections": conns,
                         "subjects": p.subjects.map { card in
                             ["id": Self.shortID(card.id), "name": card.name,
                              "kind": card.kind,
                              "desc": String(card.desc.prefix(120)),
                              "ref_images": card.refFiles.count,
                              "version": card.version,
                              "locked": card.locked] as [String: Any]
                         },
                         "other_projects": projects.filter { $0.id != p.id }.map { $0.name }])

        case "create_project":
            let name = try AgentTools.reqString(args, "name")
            let project = Project(name: name)
            projects.insert(project, at: 0)
            currentProjectID = project.id
            return done("已建项目「\(name)」",
                        ["project": name, "note": "已切换为当前项目，后续节点建在这里"],
                        created: project.id)

        case "create_node":
            let i = try requireCurrent()
            let kindRaw = try AgentTools.reqString(args, "kind").lowercased()
            guard let kind = NodeKind(rawValue: kindRaw) else {
                throw AgentTools.ArgError(message: "kind 必须是 text / image / video / storyboard / audio / subject / markdown / group，收到「\(kindRaw)」")
            }
            let title = try AgentTools.reqString(args, "title")
            let prompt: String
            if kind.isGeneratable || kind == .text || kind == .markdown {
                prompt = try AgentTools.reqString(args, "prompt")
            } else {
                prompt = AgentTools.optString(args, "prompt") ?? ""
            }
            let aspect = try AgentTools.validAspect(
                AgentTools.optString(args, "aspect_ratio")
                    ?? AgentTools.optString(args, "aspect"))
            let duration = AgentTools.clampedDuration(AgentTools.optInt(args, "duration"))
            let pos = Self.nextPosition(kind: kind, in: projects[i])
            let node = CanvasNode(kind: kind, title: title, prompt: prompt,
                                  x: Double(pos.x), y: Double(pos.y),
                                  aspectRatio: aspect, duration: duration)
            projects[i].nodes.append(node)
            projects[i].updatedAt = Date()
            return done("已建\(kind.label)节点「\(title)」",
                        ["node": nodeDict(node),
                         "note": "位置已由 App 自动排版"])

        case "update_node":
            let i = try requireCurrent()
            let ref = try AgentTools.reqString(args, "node")
            let node = try resolveNode(ref, in: projects[i])
            guard let ni = projects[i].nodes.firstIndex(where: { $0.id == node.id })
            else { throw AgentTools.ArgError(message: "节点不存在") }
            var changed: [String] = []
            if let v = AgentTools.optString(args, "title") {
                projects[i].nodes[ni].title = v; changed.append("标题")
            }
            if let v = AgentTools.optString(args, "prompt") {
                projects[i].nodes[ni].prompt = v; changed.append("提示词")
            }
            if AgentTools.optString(args, "aspect_ratio") != nil
                || AgentTools.optString(args, "aspect") != nil {
                projects[i].nodes[ni].aspectRatio = try AgentTools.validAspect(
                    AgentTools.optString(args, "aspect_ratio")
                        ?? AgentTools.optString(args, "aspect"))
                changed.append("画幅")
            }
            if let v = AgentTools.optInt(args, "duration") {
                projects[i].nodes[ni].duration = AgentTools.clampedDuration(v)
                changed.append("时长")
            }
            guard !changed.isEmpty else {
                throw AgentTools.ArgError(message: "update_node 没带要改的字段（title/prompt/aspect_ratio/duration）")
            }
            projects[i].updatedAt = Date()
            let updated = projects[i].nodes[ni]
            return done("已改「\(updated.title)」的\(changed.joined(separator: "、"))",
                        ["node": nodeDict(updated), "changed": changed])

        case "connect_nodes":
            let i = try requireCurrent()
            let from = try resolveNode(try AgentTools.reqString(args, "from"), in: projects[i])
            let to = try resolveNode(try AgentTools.reqString(args, "to"), in: projects[i])
            guard from.id != to.id else {
                throw AgentTools.ArgError(message: "不能把节点连到它自己")
            }
            if projects[i].connections.contains(where: { $0.from == from.id && $0.to == to.id }) {
                return done("「\(from.title)」→「\(to.title)」已经连着了",
                            ["from": from.title, "to": to.title, "already_connected": true])
            }
            projects[i].connections.append(Connection(from: from.id, to: to.id))
            projects[i].updatedAt = Date()
            return done("已连接「\(from.title)」→「\(to.title)」",
                        ["from": from.title, "to": to.title])

        case "delete_node":
            let i = try requireCurrent()
            let node = try resolveNode(try AgentTools.reqString(args, "node"), in: projects[i])
            projects[i].nodes.removeAll { $0.id == node.id }
            projects[i].connections.removeAll { $0.from == node.id || $0.to == node.id }
            for ni in projects[i].nodes.indices {
                if projects[i].nodes[ni].groupID == node.id {
                    projects[i].nodes[ni].groupID = nil
                }
                for si in projects[i].nodes[ni].shots.indices {
                    if projects[i].nodes[ni].shots[si].imageNodeID == node.id {
                        projects[i].nodes[ni].shots[si].imageNodeID = nil
                        projects[i].nodes[ni].shots[si].status = "idle"
                    }
                    if projects[i].nodes[ni].shots[si].videoNodeID == node.id {
                        projects[i].nodes[ni].shots[si].videoNodeID = nil
                        projects[i].nodes[ni].shots[si].status = "idle"
                    }
                }
            }
            for ti in projects[i].timeline.tracks.indices {
                for ci in projects[i].timeline.tracks[ti].clips.indices
                where projects[i].timeline.tracks[ti].clips[ci].nodeID == node.id {
                    projects[i].timeline.tracks[ti].clips[ci].nodeID = nil
                }
            }
            projects[i].updatedAt = Date()
            return done("已删除节点「\(node.title)」",
                        ["deleted": node.title,
                         "remaining_nodes": projects[i].nodes.count])

        case "generate_image", "generate_video":
            let i = try requireCurrent()
            let want: NodeKind = call.name == "generate_image" ? .image : .video
            let node = try resolveNode(try AgentTools.reqString(args, "node"), in: projects[i])
            guard node.kind == want else {
                throw AgentTools.ArgError(
                    message: "「\(node.title)」是\(node.kind.label)节点，不能用 \(call.name)")
            }
            guard !node.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AgentTools.ArgError(message: "「\(node.title)」提示词是空的，先 update_node 写提示词")
            }
            guard node.status != .running && node.status != .queued else {
                throw AgentTools.ArgError(message: "「\(node.title)」已经在生成中了")
            }
            if let ni = projects[i].nodes.firstIndex(where: { $0.id == node.id }) {
                projects[i].nodes[ni].status = .queued
                projects[i].nodes[ni].progress = 0
                projects[i].nodes[ni].errorMessage = nil
            }
            projects[i].updatedAt = Date()
            return done("已开始生成「\(node.title)」（画布上看进度）",
                        ["node": node.title, "status": "queued",
                         "note": "异步生成已触发，不要声称已经生成完成"],
                        genProject: projects[i].id, genNode: node.id)

        case "plan_update":
            guard let raw = args["steps"] as? [Any] else {
                throw AgentTools.ArgError(message: "缺少必填参数 steps（字符串数组）")
            }
            let titles = raw.compactMap { ($0 as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !titles.isEmpty else {
                throw AgentTools.ArgError(message: "steps 不能为空")
            }
            let capped = Array(titles.prefix(12))
            let completed = max(0, min(capped.count,
                                       AgentTools.optInt(args, "completed") ?? 0))
            let steps = capped.enumerated().map { idx, title in
                PlanStep(title: title,
                         status: idx < completed ? "done"
                             : (idx == completed ? "running" : "pending"))
            }
            return done("计划 \(completed)/\(capped.count)：\(capped[min(completed, capped.count - 1)])",
                        ["steps": capped, "completed": completed],
                        plan: steps)

        case "quote_estimate":
            var images = AgentTools.optInt(args, "images")
            var videos = AgentTools.optInt(args, "videos")
            if images == nil && videos == nil, let i = currentIndex {
                images = projects[i].nodes.filter { $0.kind == .image && $0.status != .done }.count
                videos = projects[i].nodes.filter { $0.kind == .video && $0.status != .done }.count
            }
            let quote = QuoteEstimate(
                images: max(0, images ?? 0), videos: max(0, videos ?? 0),
                avgVideoSeconds: AgentTools.clampedDuration(
                    AgentTools.optInt(args, "avg_video_seconds")))
            return done(quote.summary,
                        ["images": quote.images, "videos": quote.videos,
                         "avg_video_seconds": quote.avgVideoSeconds,
                         "estimated_seconds": quote.estimatedSeconds,
                         "estimated_tokens": quote.estimatedTokens,
                         "note": "估算值，非实际计费"])

        case "create_storyboard":
            let i = try requireCurrent()
            let title = try AgentTools.reqString(args, "title")
            let script = AgentTools.optString(args, "script") ?? ""
            var shots: [Shot] = []
            if let raw = args["shots"] as? [[String: Any]] {
                shots = ShotOps.renumber(raw.enumerated().map {
                    StoryboardShotsParser.shot(from: $0.element, index: $0.offset)
                })
            }
            let pos = Self.nextPosition(kind: .storyboard, in: projects[i])
            let node = CanvasNode(kind: .storyboard, title: title,
                                  x: Double(pos.x), y: Double(pos.y),
                                  shots: shots, scriptText: script)
            projects[i].nodes.append(node)
            projects[i].updatedAt = Date()
            return done("已建分镜表「\(title)」（\(shots.count) 个镜头）",
                        ["node": nodeDict(node),
                         "note": "逐镜生成在分镜节点里，或 batch_generate 批量生成"])

        case "add_shot":
            let i = try requireCurrent()
            let node = try resolveNode(try AgentTools.reqString(args, "node"), in: projects[i])
            guard node.kind == .storyboard else {
                throw AgentTools.ArgError(message: "「\(node.title)」不是分镜脚本节点")
            }
            guard let ni = projects[i].nodes.firstIndex(where: { $0.id == node.id })
            else { throw AgentTools.ArgError(message: "节点不存在") }
            let shot = Shot(
                visual: try AgentTools.reqString(args, "visual"),
                dialogue: AgentTools.optString(args, "dialogue") ?? "",
                imagePrompt: AgentTools.optString(args, "image_prompt") ?? "",
                videoPrompt: AgentTools.optString(args, "video_prompt") ?? "",
                duration: AgentTools.clampedDuration(AgentTools.optInt(args, "duration")),
                subjectRefs: AgentTools.optString(args, "subjects") ?? "")
            projects[i].nodes[ni].shots = ShotOps.add(projects[i].nodes[ni].shots, shot: shot)
            projects[i].updatedAt = Date()
            let count = projects[i].nodes[ni].shots.count
            return done("已给「\(node.title)」加镜头\(count)",
                        ["storyboard": node.title, "shots": count])

        case "update_shot":
            let i = try requireCurrent()
            let node = try resolveNode(try AgentTools.reqString(args, "node"), in: projects[i])
            guard node.kind == .storyboard else {
                throw AgentTools.ArgError(message: "「\(node.title)」不是分镜脚本节点")
            }
            guard let shotNo = AgentTools.optInt(args, "shot_no") else {
                throw AgentTools.ArgError(message: "缺少必填参数 shot_no")
            }
            guard let ni = projects[i].nodes.firstIndex(where: { $0.id == node.id }),
                  let si = projects[i].nodes[ni].shots.firstIndex(where: { $0.no == shotNo })
            else {
                throw AgentTools.ArgError(
                    message: "「\(node.title)」没有镜头\(shotNo)，共 \(node.shots.count) 个镜头")
            }
            var changed: [String] = []
            if let v = AgentTools.optString(args, "visual") {
                projects[i].nodes[ni].shots[si].visual = v; changed.append("画面")
            }
            if let v = args["dialogue"] as? String {
                projects[i].nodes[ni].shots[si].dialogue = v; changed.append("台词")
            }
            if let v = AgentTools.optString(args, "image_prompt") {
                projects[i].nodes[ni].shots[si].imagePrompt = v; changed.append("首帧提示词")
            }
            if let v = AgentTools.optString(args, "video_prompt") {
                projects[i].nodes[ni].shots[si].videoPrompt = v; changed.append("视频提示词")
            }
            if let v = AgentTools.optInt(args, "duration") {
                projects[i].nodes[ni].shots[si].duration = AgentTools.clampedDuration(v)
                changed.append("时长")
            }
            if let v = args["subjects"] as? String {
                projects[i].nodes[ni].shots[si].subjectRefs = v; changed.append("关联主体")
            }
            guard !changed.isEmpty else {
                throw AgentTools.ArgError(message: "update_shot 没带要改的字段")
            }
            projects[i].updatedAt = Date()
            return done("已改「\(node.title)」镜头\(shotNo)的\(changed.joined(separator: "、"))",
                        ["storyboard": node.title, "shot_no": shotNo, "changed": changed])

        case "create_subject":
            let i = try requireCurrent()
            let name = try AgentTools.reqString(args, "name")
            let kind = AgentTools.optString(args, "kind") ?? "角色"
            guard SubjectCard.kinds.contains(kind) else {
                throw AgentTools.ArgError(message: "主体类型必须是 角色 / 场景 / 道具，收到「\(kind)」")
            }
            if projects[i].subjects.contains(where: { $0.name == name }) {
                throw AgentTools.ArgError(message: "主体「\(name)」已经存在，提示词里直接 @\(name) 引用")
            }
            let desc = AgentTools.optString(args, "desc") ?? ""
            let card = SubjectCard(name: name, kind: kind, desc: desc)
            projects[i].subjects.append(card)
            let pos = Self.nextPosition(kind: .subject, in: projects[i])
            let node = CanvasNode(kind: .subject, title: name, prompt: desc,
                                  x: Double(pos.x), y: Double(pos.y),
                                  subjectID: card.id)
            projects[i].nodes.append(node)
            projects[i].updatedAt = Date()
            return done("已建主体卡「\(name)」（\(kind)），提示词里用 @\(name) 引用",
                        ["subject": ["id": Self.shortID(card.id), "name": name,
                                     "kind": kind] as [String: Any],
                         "node": nodeDict(node)])

        case "batch_generate":
            let i = try requireCurrent()
            let kindRaw = (AgentTools.optString(args, "kind") ?? "all").lowercased()
            let wanted: [NodeKind]
            switch kindRaw {
            case "all": wanted = [.image, .video, .audio]
            case "image": wanted = [.image]
            case "video": wanted = [.video]
            case "audio": wanted = [.audio]
            default:
                throw AgentTools.ArgError(message: "kind 必须是 image / video / audio / all，收到「\(kindRaw)」")
            }
            var ids: [UUID] = []
            var titles: [String] = []
            for ni in projects[i].nodes.indices {
                let n = projects[i].nodes[ni]
                guard wanted.contains(n.kind),
                      n.status != .running, n.status != .queued,
                      !n.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { continue }
                projects[i].nodes[ni].status = .queued
                projects[i].nodes[ni].progress = 0
                projects[i].nodes[ni].errorMessage = nil
                ids.append(n.id); titles.append(n.title)
            }
            guard !ids.isEmpty else {
                throw AgentTools.ArgError(message: "没有可批量生成的节点（提示词为空或已在生成中）")
            }
            projects[i].updatedAt = Date()
            return done("已开始批量生成 \(ids.count) 个节点（并发上限 3，画布上看进度）",
                        ["queued": titles, "count": ids.count,
                         "note": "异步批量生成已触发，不要声称已经生成完成"],
                        batchProject: projects[i].id, batchNodes: ids)

        case "inspect_timeline":
            let i = try requireCurrent()
            let doc = projects[i].timeline
            return done("时间线 \(doc.clipCount) 个片段、总时长 \(String(format: "%.1f", doc.duration)) 秒、画幅 \(doc.aspectRatio)",
                        ["aspect_ratio": doc.aspectRatio, "fps": doc.fps,
                         "duration": doc.duration, "clip_count": doc.clipCount,
                         "tracks": doc.tracks.map { track in
                             ["name": track.name, "kind": track.kind.rawValue,
                              "muted": track.muted,
                              "clips": track.sortedClips.map { clip in
                                  ["title": clip.title, "start": clip.start,
                                   "duration": clip.duration,
                                   "speed": clip.speed,
                                   "transition": clip.transition,
                                   "text": String(clip.text.prefix(60)),
                                   "has_source": clip.sourceURL != nil
                                       || clip.sourceFile != nil] as [String: Any]
                              }] as [String: Any]
                         }])

        case "add_to_timeline":
            let i = try requireCurrent()
            if AgentTools.optBool(args, "all_shots") {
                let before = projects[i].timeline.clipCount
                let storyboards = projects[i].nodes.filter {
                    $0.kind == .storyboard && !$0.shots.isEmpty
                }
                if !storyboards.isEmpty {
                    for sb in storyboards {
                        projects[i].timeline = TimelineFactory
                            .appendingStoryboard(sb, project: projects[i],
                                                 to: projects[i].timeline)
                    }
                } else {
                    let videos = projects[i].nodes
                        .filter { $0.kind == .video }
                        .sorted { ($0.y, $0.x) < ($1.y, $1.x) }
                    guard !videos.isEmpty else {
                        throw AgentTools.ArgError(
                            message: "没有分镜镜头也没有视频节点，先建分镜或生成视频")
                    }
                    for node in videos {
                        projects[i].timeline = TimelineFactory.appending(
                            node: node, project: projects[i],
                            to: projects[i].timeline)
                    }
                }
                projects[i].timeline = TimelineOps.sanitized(projects[i].timeline)
                projects[i].updatedAt = Date()
                let added = projects[i].timeline.clipCount - before
                return done("已把全部镜头加入时间线（新增 \(added) 个片段，总时长 \(String(format: "%.1f", projects[i].timeline.duration)) 秒）",
                            ["added_clips": added,
                             "duration": projects[i].timeline.duration])
            }
            let node = try resolveNode(
                try AgentTools.reqString(args, "node"), in: projects[i])
            let before = projects[i].timeline.clipCount
            projects[i].timeline = TimelineOps.sanitized(
                TimelineFactory.appending(node: node, project: projects[i],
                                          to: projects[i].timeline))
            let added = projects[i].timeline.clipCount - before
            guard added > 0 else {
                throw AgentTools.ArgError(
                    message: "「\(node.title)」是\(node.kind.label)节点，不能加入时间线（视频/图片/音频/分镜脚本可以）")
            }
            projects[i].updatedAt = Date()
            return done("已把「\(node.title)」加入时间线（新增 \(added) 个片段）",
                        ["node": node.title, "added_clips": added,
                         "duration": projects[i].timeline.duration])

        case "timeline_rough_cut":
            let i = try requireCurrent()
            let doc = TimelineFactory.roughCut(project: projects[i])
            guard doc.clipCount > 0 else {
                throw AgentTools.ArgError(
                    message: "没有可粗剪的素材：先建分镜脚本或视频节点")
            }
            projects[i].timeline = doc
            projects[i].updatedAt = Date()
            let subs = TimelineOps.subtitleClips(doc).count
            return done("一键粗剪完成：\(doc.clipCount) 个片段、\(subs) 条字幕、总时长 \(String(format: "%.1f", doc.duration)) 秒",
                        ["clip_count": doc.clipCount, "subtitles": subs,
                         "duration": doc.duration,
                         "note": "在画布工具栏「时间线」里精剪和导出"])

        case "export_timeline":
            let i = try requireCurrent()
            let doc = projects[i].timeline
            let videoClips = doc.tracks
                .filter { $0.kind == .video || $0.kind == .image }
                .flatMap { $0.clips }
            guard !videoClips.isEmpty else {
                throw AgentTools.ArgError(
                    message: "时间线还没有视频片段，先 timeline_rough_cut 一键粗剪")
            }
            guard videoClips.contains(where: {
                $0.sourceURL != nil || $0.sourceFile != nil
            }) else {
                throw AgentTools.ArgError(
                    message: "时间线片段都还没有生成好的素材，先生成视频再导出")
            }
            return done("已开始导出成片（\(String(format: "%.1f", doc.duration)) 秒，进度在时间线页面，导完可存相册/分享）",
                        ["duration": doc.duration, "clip_count": doc.clipCount,
                         "note": "异步导出已触发，不要声称已经导出完成"],
                        exportProject: projects[i].id)

        default:
            throw AgentTools.ArgError(
                message: "未知工具 \(call.name)，可用：\(AgentTools.allNames.joined(separator: "、"))")
        }
    }
}

// MARK: - Agent loop state machine

struct AgentLoopState {
    var round: Int = 0
    var maxRounds: Int = 8
    /// True when the user confirmed a plan (or explicitly asked to
    /// generate): gated tools may execute without another confirm card.
    var authorized: Bool = false
    var executedCount: Int = 0
    var createdProjectID: UUID? = nil
}

enum AgentLoopDecision: Equatable {
    case execute([ToolCallRequest])
    case awaitConfirmation([ToolCallRequest])
    case finished(String)
    case roundLimit
}

enum AgentLoop {
    static func decide(response: AgentResponse,
                       state: AgentLoopState) -> AgentLoopDecision {
        if response.toolCalls.isEmpty {
            return .finished(response.text)
        }
        if state.round >= state.maxRounds {
            return .roundLimit
        }
        if !state.authorized
            && response.toolCalls.contains(where: { AgentTools.isGated($0.name) }) {
            return .awaitConfirmation(response.toolCalls)
        }
        return .execute(response.toolCalls)
    }
}
