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
    var packageProjectID: UUID? = nil      // set by export_project (share sheet)
    var subjectSaveProjectID: UUID? = nil  // set by save_to_subject
    var subjectSaveNodeID: UUID? = nil
    var appliedSkillID: String? = nil      // set by apply_skill
    var skillCleared: Bool = false         // set by apply_skill clear
    var workflowRunProjectID: UUID? = nil  // set by run_workflow
    var workflowRunNodeIDs: [UUID] = []
    var mcpServerName: String? = nil       // set by mcp_call (async)
    var mcpToolName: String? = nil
    var mcpArgumentsJSON: String? = nil
}

// MARK: - Tool registry

enum AgentTools {
    static let allNames = ["inspect_canvas", "create_project", "create_node",
                           "update_node", "connect_nodes", "delete_node",
                           "generate_image", "generate_video",
                           "generate_audio",
                           "plan_update", "create_storyboard", "add_shot",
                           "update_shot", "create_subject", "batch_generate",
                           "inspect_timeline", "add_to_timeline",
                           "timeline_rough_cut", "export_timeline",
                           "quote_estimate", "export_project",
                           "set_favorite", "save_to_subject",
                           "list_skills", "apply_skill",
                           "apply_workflow", "run_workflow",
                           "create_director", "mcp_call"]

    /// Tools that spend generation quota or destroy work: they need the
    /// confirm gate (plan confirmation authorizes them for that plan;
    /// ad-hoc requests show an inline confirm card first).
    static let gatedNames: Set<String> = ["generate_image", "generate_video",
                                          "generate_audio",
                                          "delete_node", "batch_generate",
                                          "export_timeline", "run_workflow",
                                          "timeline_rough_cut",
                                          "mcp_call"]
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
        case "generate_audio": return "生成配音"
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
        case "export_project": return "导出工程包"
        case "set_favorite": return "收藏"
        case "save_to_subject": return "存为主体卡"
        case "list_skills": return "查看技能"
        case "apply_skill": return "应用技能"
        case "apply_workflow": return "应用工作流"
        case "run_workflow": return "运行工作流"
        case "create_director": return "新建导演台"
        case "mcp_call": return "调用外部 MCP"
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
        case "generate_audio": return "waveform"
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
        case "export_project": return "shippingbox"
        case "set_favorite": return "star"
        case "save_to_subject": return "person.crop.rectangle.badge.plus"
        case "list_skills": return "graduationcap"
        case "apply_skill": return "wand.and.stars"
        case "apply_workflow": return "square.stack.3d.up"
        case "run_workflow": return "play.circle"
        case "create_director": return "cube.transparent"
        case "mcp_call": return "puzzlepiece.extension"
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
                 ["name": str("项目名（片名）"),
                  "aspect_ratio": str("画幅：9:16 / 16:9 / 1:1 / 4:3 / 3:4 / 21:9，默认用用户在输入框选的画幅")],
                 required: ["name"]),
            tool("create_node",
                 "在当前项目新建节点，位置由 App 自动排版（分镜竖排），不要给坐标。图片节点是首帧，视频节点连在对应图片后面。",
                 ["kind": str("节点类型：text / image / video / audio / markdown（分镜表用 create_storyboard，主体卡用 create_subject，导演台用 create_director）"),
                  "title": str("节点标题，如「镜头1 首帧」「镜头1 视频」"),
                  "prompt": str("提示词：图片写画面（人物/场景/光线/构图），视频写镜头运动与动作、声音"),
                  "aspect_ratio": str("画幅：9:16 / 16:9 / 1:1 / 4:3 / 3:4 / 21:9 / 2:3 / 3:2 / 4:5 / 5:4，默认 9:16"),
                  "duration": int("视频时长秒，4-15，默认 6"),
                  "image_size": str("图片尺寸档位：0.5K / 1K / 2K / 4K / 8K，默认 2K"),
                  "count": int("一次生成图片张数，1-9，默认 1"),
                  "seed": int("随机种子（可选，固定后可复现）"),
                  "negative_prompt": str("负面提示词（可选）"),
                  "reference_mode": str("参考模式：none / reference / first_frame / last_frame / first_last / full，默认 reference"),
                  "camera_move": str("视频运镜：固定 / 推近 / 拉远 / 左摇 / 右摇 / 环绕 / 升降（可选）")],
                 required: ["kind", "title", "prompt"]),
            tool("update_node", "修改已有节点的标题/提示词/画幅/时长/生成参数，只传要改的字段。",
                 ["node": nodeRef,
                  "title": str("新标题"),
                  "prompt": str("新提示词"),
                  "aspect_ratio": str("新画幅"),
                  "duration": int("新时长秒，4-15"),
                  "image_size": str("图片尺寸档位：0.5K / 1K / 2K / 4K / 8K"),
                  "count": int("一次生成图片张数，1-9"),
                  "seed": int("随机种子"),
                  "negative_prompt": str("负面提示词"),
                  "reference_mode": str("参考模式：none / reference / first_frame / last_frame / first_last / full"),
                  "camera_move": str("视频运镜：固定 / 推近 / 拉远 / 左摇 / 右摇 / 环绕 / 升降")],
                 required: ["node"]),
            tool("connect_nodes", "把两个节点连起来（上游结果喂给下游，如首帧图→视频）。",
                 ["from": nodeRef, "to": nodeRef], required: ["from", "to"]),
            tool("delete_node", "删除一个节点和它的连线。不可恢复。",
                 ["node": nodeRef], required: ["node"]),
            tool("generate_image", "对一个图片节点触发生图（异步，画布上看进度）。",
                 ["node": nodeRef], required: ["node"]),
            tool("generate_video", "对一个视频节点触发生视频（异步，画布上看进度；上游首帧图会自动作参考）。",
                 ["node": nodeRef], required: ["node"]),
            tool("generate_audio", "对一个音频/配音节点触发配音生成（异步，画布上看进度）。",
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
                 "批量生成当前项目里未生成的节点（并发上限 3，画布上看进度；已生成的不会重复生成，单批最多 24 个）。kind: image 只图 / video 只视频 / audio 只配音 / all 全部可生成节点。",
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
                 "一键粗剪：用分镜镜头（或全部视频节点）重建整条时间线，台词自动变字幕、匹配配音进配音轨。会替换现有时间线（弹确认）。",
                 [:]),
            tool("export_timeline",
                 "把时间线导出成 MP4 成片（异步，进度和分享在时间线页面）。时间线为空时先 timeline_rough_cut。",
                 [:]),
            tool("quote_estimate",
                 "按当前渠道的价格表估算生成成本与耗时（渠道未设单价时给 token/耗时估算并单列未计价项；估算值，非实际账单）。不传数量时按当前项目未生成的图片/视频节点数估算。用户问价格/多少钱/渠道模型时用它。",
                 ["images": int("要生成的图片张数"),
                  "videos": int("要生成的视频条数"),
                  "audios": int("要生成的配音条数（未设单价时单列未计价）"),
                  "avg_video_seconds": int("平均每条视频时长秒，默认 6")]),
            tool("export_project",
                 "把当前项目导出成工程包（.zip，含节点/主体卡/时间线/本地素材），弹出系统分享面板让用户保存或发送。导入工程包在「项目」页点导入按钮（需要用户选文件，你不能代选）。",
                 [:]),
            tool("set_favorite",
                 "收藏/取消收藏一个节点（资产库可按收藏筛选）。不传 favorite 时切换当前状态。",
                 ["node": nodeRef,
                  "favorite": ["type": "boolean",
                               "description": "true 收藏 / false 取消收藏（可选）"] as [String: Any]],
                 required: ["node"]),
            tool("save_to_subject",
                 "把一个已有图片结果的图片节点存为主体卡（角色参考图 + 设定），之后提示词里 @节点标题 引用。节点还没有图片时先生成。",
                 ["node": nodeRef], required: ["node"]),
            tool("list_skills",
                 "查看可用技能（画布方法/导演风格/模型提示词/爆款复刻/制作流程）和工作流模板、案例库概览。用户问技能、工作流、模板、案例时先用它，不要编造名字。",
                 ["category": str("只看某个分类（可选），如 导演风格")]),
            tool("apply_skill",
                 "把一个技能设为当前技能，之后你的方案和提示词按它的方法工作（下一条消息起生效）。clear=true 时取消当前技能。",
                 ["skill": str("技能名或 id，如「电影感」「钩子结构」"),
                  "clear": ["type": "boolean",
                            "description": "true 时取消当前技能（忽略 skill）"] as [String: Any]]),
            tool("apply_workflow",
                 "把一个工作流模板套用到画布：整组节点+连线一次建好（不触发生成）。默认套到当前项目下方，new_project=true 时新建项目再套。",
                 ["workflow": str("工作流名或 id，如「爆款复刻」「首帧→视频标准链」"),
                  "new_project": ["type": "boolean",
                                  "description": "true 时新建项目（默认 false）"] as [String: Any],
                  "project_name": str("new_project 时的项目名（可选）")],
                 required: ["workflow"]),
            tool("run_workflow",
                 "运行工作流：按连线拓扑分批生成（无连线并行，上游失败跳过下游）。group 传分组节点标题只跑该组；nodes 传节点标题数组只跑这些；都不传跑当前项目全部可生成节点。异步执行，画布上看进度。",
                 ["group": str("分组节点标题或短 id（可选）"),
                  "nodes": ["type": "array",
                            "description": "节点标题数组（可选）",
                            "items": ["type": "string"]] as [String: Any]]),
            tool("create_director",
                 "新建 3D 导演台节点：选片场模板、放角色、预置全景/中景机位，用户在节点里摆位调机位后可导出首帧参考图和分镜表。需要先定站位/构图再生成时用它。",
                 ["title": str("节点标题，如「导演台 · 客厅对峙」"),
                  "template": str("片场模板：客厅 / 办公室 / 街道 / 教室 / 咖啡馆 / 舞台 / 空场，默认客厅"),
                  "characters": ["type": "array",
                                 "description": "角色名数组，如 [\"少年\", \"陌生人\"]",
                                 "items": ["type": "string"]] as [String: Any]]),
            tool("mcp_call",
                 "调用用户已配置的外部 MCP 服务器工具（在「我的 → MCP」里配置）。只有用户明确要求用外部工具时才调用；没配置会报错，不要编造服务器名。",
                 ["server": str("MCP 服务器名（用户配置的名字）"),
                  "tool": str("工具名"),
                  "arguments": ["type": "object",
                                "description": "工具参数对象"] as [String: Any]],
                 required: ["server", "tool"]),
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
    static func validAspect(_ raw: String?,
                            fallback: String = "9:16") throws -> String {
        guard let raw else { return ParamCompat.sanitizeAspect(fallback) }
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
    /// 2.0.2 composer context: user-selected 画幅 + reference image
    /// files attached in chat. New projects/nodes inherit both.
    var defaultAspect: String = "9:16"
    var referenceFiles: [String] = []
    /// Active channel for pricing / channel questions (Phase 4).
    /// Optional so pure-logic tests can run without one.
    var channel: ModelChannel? = nil
    /// Phase 6 skills / workflows. Defaults are the builtin
    /// catalogs; AppStore passes merged custom state and reads
    /// activeSkillID back after apply_skill.
    var skills: [SkillDef] = SkillCatalog.builtin
    var workflows: [WorkflowTemplate] = WorkflowCatalog.builtin
    var activeSkillID: String? = nil
    /// Phase 7 external MCP servers the user configured (names only;
    /// the actual call is async and runs in AgentRunner).
    var mcpServerNames: [String] = []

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
        case .image, .storyboard, .group, .director: x = 40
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

    private func nodeDict(_ n: CanvasNode,
                          in project: Project? = nil) -> [String: Any] {
        var d: [String: Any] = [
            "id": Self.shortID(n.id), "kind": n.kind.rawValue, "title": n.title,
            "status": n.status.rawValue, "aspect_ratio": n.aspectRatio,
            "duration": n.duration,
            "prompt": String(n.prompt.prefix(160)),
            "prompt_chars": n.prompt.count,
            "prompt_truncated": n.prompt.count > 160,
            "has_result": n.hasResult,
            "has_reference_image": n.referenceFile != nil,
            "favorite": n.favorite,
            "history_count": n.historyURLs.count]
        if n.status == .running || n.status == .queued {
            d["progress"] = n.progress
        }
        if let err = n.errorMessage, !err.isEmpty {
            d["error"] = String(err.prefix(200))
        }
        if let project {
            if let gid = n.groupID,
               let g = project.nodes.first(where: { $0.id == gid }) {
                d["group"] = g.title
            }
            if let sid = n.subjectID,
               let card = project.subjects.first(where: { $0.id == sid }) {
                d["subject"] = card.name
            }
        }
        if n.kind == .storyboard {
            d["shots"] = n.shots.map { shot in
                ["no": shot.no, "visual": String(shot.visual.prefix(80)),
                 "dialogue": String(shot.dialogue.prefix(60)),
                 "duration": shot.duration, "status": shot.status,
                 "subjects": shot.subjectRefs,
                 "has_image_node": shot.imageNodeID != nil,
                 "has_video_node": shot.videoNodeID != nil] as [String: Any]
            }
            d["script_chars"] = n.scriptText.count
        }
        if n.locked { d["locked"] = true }
        if let sid = n.subjectID { d["subject_id"] = Self.shortID(sid) }
        if let gid = n.groupID { d["group_id"] = Self.shortID(gid) }
        if n.kind == .audio {
            d["voice"] = n.voice; d["emotion"] = n.emotion
            d["has_audio"] = n.audioFile != nil
        }
        if n.kind == .director {
            let scene = DirectorScene.from(json: n.directorJSON)
            d["director"] = [
                "template": scene.template,
                "characters": scene.characters.map { $0.name },
                "props": scene.props.count,
                "cameras": scene.cameras.map {
                    "\($0.name)(\($0.shotType))" },
                "duration": scene.duration,
            ] as [String: Any]
        }
        if n.kind == .image || n.kind == .video {
            d["image_size"] = n.imageSize
            d["count"] = n.count
            d["reference_mode"] = n.referenceMode
            if let seed = n.seed { d["seed"] = seed }
            if !n.cameraMove.isEmpty { d["camera_move"] = n.cameraMove }
            d["result_count"] = n.allResultURLs.count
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
            throw AgentTools.ArgError(message: "还没有项目。用户明确要建项目时才 create_project；只是查看/提问时如实告诉用户还没有项目，不要擅自建")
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
                  exportProject: UUID? = nil,
                  packageProject: UUID? = nil,
                  subjectSaveNode: UUID? = nil,
                  appliedSkill: String? = nil,
                  skillCleared: Bool = false,
                  workflowRunProject: UUID? = nil,
                  workflowRunNodes: [UUID] = [],
                  mcpServer: String? = nil,
                  mcpTool: String? = nil,
                  mcpArguments: String? = nil) -> ToolExecutionResult {
            var p = payload; p["ok"] = true
            return ToolExecutionResult(
                callID: call.id, name: call.name, ok: true, summary: summary,
                contentForModel: AgentTools.jsonString(p),
                createdProjectID: created, generationProjectID: genProject,
                generationNodeID: genNode, planSteps: plan,
                batchProjectID: batchProject, batchNodeIDs: batchNodes,
                exportProjectID: exportProject,
                packageProjectID: packageProject,
                subjectSaveProjectID: subjectSaveNode != nil
                    ? projects[currentIndex ?? 0].id : nil,
                subjectSaveNodeID: subjectSaveNode,
                appliedSkillID: appliedSkill,
                skillCleared: skillCleared,
                workflowRunProjectID: workflowRunProject,
                workflowRunNodeIDs: workflowRunNodes,
                mcpServerName: mcpServer,
                mcpToolName: mcpTool,
                mcpArgumentsJSON: mcpArguments)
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
            let channelDict: [String: Any]
            if let ch = channel {
                channelDict = ["name": ch.name,
                               "protocol": ch.protocolKind,
                               "text_model": ch.textModel,
                               "image_model": ch.imageModel,
                               "video_model": ch.videoModel,
                               "audio_model": ch.audioModel,
                               "priced_kinds": Array(Set(
                                   ch.prices.filter { $0.unitPrice > 0 }
                                       .map { $0.kind })).sorted()]
            } else {
                channelDict = ["name": "未配置"]
            }
            let dangling = p.connections.count - conns.count
            let activeSkillName = skills.first(where: {
                $0.id == activeSkillID && $0.enabled })?.name
            return done("项目「\(p.name)」共 \(p.nodes.count) 个节点、\(conns.count) 条连线、\(p.subjects.count) 个主体",
                        ["project": p.name,
                         "project_aspect_ratio": p.aspectRatio,
                         "composer_aspect_ratio": defaultAspect,
                         "attached_reference_images": referenceFiles.count,
                         "active_skill": activeSkillName ?? "",
                         "channel": channelDict,
                         "nodes": p.nodes.map { nodeDict($0, in: p) },
                         "connections": conns,
                         "dangling_connections": dangling,
                         "subjects": p.subjects.map { card in
                             ["id": Self.shortID(card.id), "name": card.name,
                              "kind": card.kind,
                              "desc": String(card.desc.prefix(120)),
                              "ref_images": card.refFiles.count,
                              "version": card.version,
                              "locked": card.locked] as [String: Any]
                         },
                         "other_projects": projects.filter { $0.id != p.id }.map {
                             ["id": Self.shortID($0.id), "name": $0.name,
                              "nodes": $0.nodes.count] as [String: Any]
                         }])

        case "create_project":
            let name = try AgentTools.reqString(args, "name")
            let ratio = try AgentTools.validAspect(
                AgentTools.optString(args, "aspect_ratio")
                    ?? AgentTools.optString(args, "aspect"),
                fallback: defaultAspect)
            var timeline = TimelineDoc.default
            timeline.aspectRatio = ratio
            var project = Project(name: name, timeline: timeline,
                                  aspectRatio: ratio)
            if !referenceFiles.isEmpty {
                project.subjects.append(SubjectCard(
                    name: "参考主体", kind: "道具",
                    desc: "用户在助手对话中添加的参考图（产品/人物/场景），生成时外观、颜色与构图保持一致",
                    refFiles: Array(referenceFiles
                        .prefix(SubjectCard.maxRefFiles))))
            }
            projects.insert(project, at: 0)
            currentProjectID = project.id
            return done("已建项目「\(name)」",
                        ["project": name, "note": "已切换为当前项目，后续节点建在这里"],
                        created: project.id)

        case "create_node":
            let i = try requireCurrent()
            let kindRaw = try AgentTools.reqString(args, "kind").lowercased()
            guard let kind = NodeKind(rawValue: kindRaw) else {
                throw AgentTools.ArgError(message: "kind 必须是 text / image / video / audio / markdown，收到「\(kindRaw)」")
            }
            // Dedicated tools own these kinds; creating them here
            // would leave orphan subject/group/storyboard nodes.
            switch kind {
            case .storyboard:
                throw AgentTools.ArgError(message: "分镜表用 create_storyboard 建，不要用 create_node")
            case .subject:
                throw AgentTools.ArgError(message: "主体卡用 create_subject 建，不要用 create_node")
            case .director:
                throw AgentTools.ArgError(message: "导演台用 create_director 建，不要用 create_node")
            case .group:
                throw AgentTools.ArgError(message: "分组由 apply_workflow 套模板时自动建，create_node 不能建空分组")
            default: break
            }
            let title = try AgentTools.reqString(args, "title")
            if projects[i].nodes.contains(where: {
                $0.title.lowercased() == title.lowercased() }) {
                throw AgentTools.ArgError(message: "已有同名节点「\(title)」，换个不重名的标题（引用节点靠标题区分）")
            }
            let prompt: String
            if kind.isGeneratable || kind == .text || kind == .markdown {
                prompt = try AgentTools.reqString(args, "prompt")
            } else {
                prompt = AgentTools.optString(args, "prompt") ?? ""
            }
            let aspect = try AgentTools.validAspect(
                AgentTools.optString(args, "aspect_ratio")
                    ?? AgentTools.optString(args, "aspect"),
                fallback: projects[i].aspectRatio)
            let duration = AgentTools.clampedDuration(AgentTools.optInt(args, "duration"))
            let pos = Self.nextPosition(kind: kind, in: projects[i])
            var node = CanvasNode(
                kind: kind, title: title, prompt: prompt,
                x: Double(pos.x), y: Double(pos.y),
                aspectRatio: aspect, duration: duration,
                imageSize: AgentTools.optString(args, "image_size") ?? "2K",
                count: AgentTools.optInt(args, "count") ?? 1,
                seed: AgentTools.optInt(args, "seed"),
                negativePrompt: AgentTools.optString(args, "negative_prompt") ?? "",
                referenceMode: AgentTools.optString(args, "reference_mode")
                    ?? "reference",
                cameraMove: AgentTools.optString(args, "camera_move") ?? "",
                directorJSON: kind == .director
                    ? DirectorScene.make(template: "客厅",
                                         characterNames: []).jsonString()
                    : "")
            if (kind == .image || kind == .video),
               let first = referenceFiles.first {
                node.referenceFile = first
                if !node.prompt.contains("@参考主体") {
                    node.prompt += " @参考主体"
                }
            }
            projects[i].nodes.append(node)
            projects[i].updatedAt = Date()
            return done("已建\(kind.label)节点「\(title)」",
                        ["node": nodeDict(node, in: projects[i]),
                         "note": "位置已由 App 自动排版"])

        case "update_node":
            let i = try requireCurrent()
            let ref = try AgentTools.reqString(args, "node")
            let node = try resolveNode(ref, in: projects[i])
            guard let ni = projects[i].nodes.firstIndex(where: { $0.id == node.id })
            else { throw AgentTools.ArgError(message: "节点不存在") }
            // 定稿锁定主体卡: agent edits to its node title/prompt
            // would rewrite the locked card via sync — refuse whole.
            if AgentTools.optString(args, "title") != nil
                || AgentTools.optString(args, "prompt") != nil,
               let sid = projects[i].nodes[ni].subjectID,
               let card = projects[i].subjects.first(
                   where: { $0.id == sid }),
               card.locked {
                throw AgentTools.ArgError(
                    message: "主体卡「@\(card.name)」已锁定定稿，不能改标题/设定；先让用户在主体卡里解锁")
            }
            var changed: [String] = []
            if let v = AgentTools.optString(args, "title") {
                if projects[i].nodes.contains(where: {
                    $0.id != node.id
                        && $0.title.lowercased() == v.lowercased() }) {
                    throw AgentTools.ArgError(message: "已有同名节点「\(v)」，换个不重名的标题")
                }
                projects[i].nodes[ni].title = v; changed.append("标题")
                // Keep the subject card name in sync so @引用 still works.
                if let sid = projects[i].nodes[ni].subjectID,
                   let ci = projects[i].subjects.firstIndex(
                       where: { $0.id == sid }) {
                    projects[i].subjects[ci].name = v
                }
            }
            if let v = AgentTools.optString(args, "prompt") {
                projects[i].nodes[ni].prompt = v; changed.append("提示词")
                if projects[i].nodes[ni].kind == .storyboard {
                    projects[i].nodes[ni].scriptText = v
                }
                if let sid = projects[i].nodes[ni].subjectID,
                   let ci = projects[i].subjects.firstIndex(
                       where: { $0.id == sid }) {
                    projects[i].subjects[ci].desc = v
                }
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
            if let v = AgentTools.optString(args, "image_size") {
                projects[i].nodes[ni].imageSize =
                    ParamCompat.sanitizeImageSize(v)
                changed.append("尺寸")
            }
            if let v = AgentTools.optInt(args, "count") {
                projects[i].nodes[ni].count = ParamCompat.clampCount(v)
                changed.append("数量")
            }
            if let v = AgentTools.optInt(args, "seed") {
                projects[i].nodes[ni].seed = v
                changed.append("种子")
            }
            if let v = args["negative_prompt"] as? String {
                projects[i].nodes[ni].negativePrompt = v
                changed.append("负面提示词")
            }
            if let v = AgentTools.optString(args, "reference_mode") {
                projects[i].nodes[ni].referenceMode =
                    ParamCompat.sanitizeReferenceMode(v)
                changed.append("参考模式")
            }
            if let v = AgentTools.optString(args, "camera_move") {
                projects[i].nodes[ni].cameraMove =
                    ParamCompat.sanitizeCameraMove(v)
                changed.append("运镜")
            }
            guard !changed.isEmpty else {
                throw AgentTools.ArgError(message: "update_node 没带要改的字段（title/prompt/aspect_ratio/duration/image_size/count/seed/negative_prompt/reference_mode/camera_move）")
            }
            projects[i].updatedAt = Date()
            let updated = projects[i].nodes[ni]
            return done("已改「\(updated.title)」的\(changed.joined(separator: "、"))",
                        ["node": nodeDict(updated, in: projects[i]), "changed": changed])

        case "connect_nodes":
            let i = try requireCurrent()
            let from = try resolveNode(try AgentTools.reqString(args, "from"), in: projects[i])
            let to = try resolveNode(try AgentTools.reqString(args, "to"), in: projects[i])
            guard from.id != to.id else {
                throw AgentTools.ArgError(message: "不能把节点连到它自己")
            }
            // Reject cycles: downstream must not feed back upstream.
            var stack = [to.id]
            var visited: Set<UUID> = []
            while let cur = stack.popLast() {
                if cur == from.id {
                    throw AgentTools.ArgError(message: "「\(from.title)」→「\(to.title)」会形成环（下游已经连回上游），不能连")
                }
                if visited.contains(cur) { continue }
                visited.insert(cur)
                stack.append(contentsOf: projects[i].connections
                    .filter { $0.from == cur }.map { $0.to })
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
            var removedSubject: String? = nil
            var keptLockedSubject: String? = nil
            if let sid = node.subjectID,
               !projects[i].nodes.contains(where: { $0.subjectID == sid }),
               let ci = projects[i].subjects.firstIndex(
                   where: { $0.id == sid }) {
                if projects[i].subjects[ci].locked {
                    keptLockedSubject = projects[i].subjects[ci].name
                } else {
                    removedSubject = projects[i].subjects[ci].name
                    projects[i].subjects.remove(at: ci)
                }
            }
            projects[i].updatedAt = Date()
            return done("已删除节点「\(node.title)」"
                        + (removedSubject.map { "，主体卡「\($0)」一并删除" } ?? "")
                        + (keptLockedSubject.map {
                            "，主体卡「\($0)」已锁定定稿，保留未删"
                          } ?? ""),
                        ["deleted": node.title,
                         "deleted_subject": removedSubject ?? "",
                         "remaining_nodes": projects[i].nodes.count])

        case "generate_image", "generate_video", "generate_audio":
            let i = try requireCurrent()
            let want: NodeKind = call.name == "generate_image" ? .image
                : (call.name == "generate_video" ? .video : .audio)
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
            guard titles.count <= 12 else {
                throw AgentTools.ArgError(message: "计划最多 12 步，收到 \(titles.count) 步，合并后再发")
            }
            let capped = titles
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
            var audios = AgentTools.optInt(args, "audios") ?? 0
            var audioSeconds = 0
            var derivedAvg: Int? = nil
            if images == nil && videos == nil, let i = currentIndex {
                // Done nodes won't regenerate; queued/running already
                // started — neither belongs in a fresh quote.
                let pendingImages = projects[i].nodes.filter {
                    $0.kind == .image && $0.status != .done
                        && $0.status != .running && $0.status != .queued
                }
                let pendingVideos = projects[i].nodes.filter {
                    $0.kind == .video && $0.status != .done
                        && $0.status != .running && $0.status != .queued
                }
                if AgentTools.optInt(args, "audios") == nil {
                    let pendingAudios = projects[i].nodes.filter {
                        $0.kind == .audio && $0.status != .done
                            && $0.status != .running
                            && $0.status != .queued
                    }
                    audios = pendingAudios.count
                    audioSeconds = pendingAudios.reduce(0) {
                        $0 + max(1, $1.duration)
                    }
                }
                // count>1 nodes generate multiple images each.
                images = pendingImages.reduce(0) {
                    $0 + ParamCompat.clampCount($1.count)
                }
                videos = pendingVideos.count
                if !pendingVideos.isEmpty {
                    derivedAvg = pendingVideos.reduce(0) { $0 + $1.duration }
                        / pendingVideos.count
                }
            }
            let quote = QuoteEstimate(
                images: max(0, images ?? 0), videos: max(0, videos ?? 0),
                avgVideoSeconds: AgentTools.clampedDuration(
                    AgentTools.optInt(args, "avg_video_seconds") ?? derivedAvg))
            if audios > 0 && audioSeconds == 0 {
                // Explicit count with no nodes to measure: ~10s per
                // line is the stated estimate basis, not a fact.
                audioSeconds = audios * 10
            }
            let priced = Pricing.estimate(
                images: quote.images, videos: quote.videos,
                avgSeconds: quote.avgVideoSeconds,
                audioSeconds: audioSeconds, channel: channel)
            var summary = Pricing.summary(
                images: quote.images, videos: quote.videos,
                avgSeconds: quote.avgVideoSeconds,
                audioSeconds: audioSeconds, channel: channel)
            summary += "\n约 \(quote.estimatedSeconds) 秒、约 \(quote.estimatedTokens) tokens（耗时/token 为估算）"
            let unknown = priced.unknown
            if audios > 0 {
                summary += "\n配音 \(audios) 条按约 \(audioSeconds) 秒计入报价"
                    + "（价格表有配音单价则计价，没有则单列未计价）"
            }
            var payload: [String: Any] = [
                "images": quote.images, "videos": quote.videos,
                "avg_video_seconds": quote.avgVideoSeconds,
                "estimated_seconds": quote.estimatedSeconds,
                "estimated_tokens": quote.estimatedTokens,
                "channel": channel?.name ?? "未配置",
                "currency": priced.currency,
                "audios": max(0, audios),
                "audio_seconds": audioSeconds,
                "lines": priced.lines,
                "unknown": unknown,
                "note": "按渠道单价估算，非实际账单；unknown 为未设单价、未计入合计的项"]
            if let amount = priced.amount {
                payload["estimated_amount"] = amount
            }
            return done(summary, payload)

        case "create_storyboard":
            let i = try requireCurrent()
            let title = try AgentTools.reqString(args, "title")
            if projects[i].nodes.contains(where: {
                $0.title.lowercased() == title.lowercased() }) {
                throw AgentTools.ArgError(message: "已有同名节点「\(title)」，换个不重名的标题")
            }
            let script = AgentTools.optString(args, "script") ?? ""
            var shots: [Shot] = []
            if let raw = args["shots"] as? [[String: Any]] {
                shots = ShotOps.renumber(raw.enumerated().map {
                    StoryboardShotsParser.shot(from: $0.element, index: $0.offset)
                })
            }
            guard shots.count <= 24 else {
                throw AgentTools.ArgError(message: "分镜表一次最多 24 个镜头，收到 \(shots.count) 个，拆成两个分镜表")
            }
            let pos = Self.nextPosition(kind: .storyboard, in: projects[i])
            let node = CanvasNode(kind: .storyboard, title: title,
                                  x: Double(pos.x), y: Double(pos.y),
                                  aspectRatio: projects[i].aspectRatio,
                                  shots: shots, scriptText: script)
            projects[i].nodes.append(node)
            projects[i].updatedAt = Date()
            let emptyShots = shots.filter {
                $0.visual.isEmpty && $0.imagePrompt.isEmpty
                    && $0.videoPrompt.isEmpty }.count
            return done("已建分镜表「\(title)」（\(shots.count) 个镜头）"
                        + (emptyShots > 0
                           ? "，其中 \(emptyShots) 个镜头画面/提示词是空的，生成前要补" : ""),
                        ["node": nodeDict(node, in: projects[i]),
                         "empty_shots": emptyShots,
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
            guard projects[i].nodes[ni].shots.count < 24 else {
                throw AgentTools.ArgError(message: "「\(node.title)」已有 24 个镜头，先拆一个新分镜表")
            }
            projects[i].nodes[ni].shots = ShotOps.add(projects[i].nodes[ni].shots, shot: shot)
            projects[i].updatedAt = Date()
            let count = projects[i].nodes[ni].shots.count
            let promptsEmpty = shot.imagePrompt.isEmpty
                && shot.videoPrompt.isEmpty
            return done("已给「\(node.title)」加镜头\(count)"
                        + (promptsEmpty
                           ? "（首帧/视频提示词是空的，生成前要补）" : ""),
                        ["storyboard": node.title, "shots": count,
                         "prompts_empty": promptsEmpty])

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
            // Editing a generated shot's prompts makes its old result
            // stale: back to idle so batch generation redoes it
            // instead of skipping it as done.
            if changed.contains("首帧提示词")
                || changed.contains("视频提示词")
                || changed.contains("画面") {
                if projects[i].nodes[ni].shots[si].status == "done"
                    || projects[i].nodes[ni].shots[si].status == "failed" {
                    projects[i].nodes[ni].shots[si].status = "idle"
                }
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
            var skippedDone = 0
            var skippedEmpty = 0
            var overflow = 0
            for ni in projects[i].nodes.indices {
                let n = projects[i].nodes[ni]
                guard wanted.contains(n.kind) else { continue }
                if n.status == .done { skippedDone += 1; continue }
                guard n.status != .running, n.status != .queued else {
                    continue
                }
                guard !n.prompt.trimmingCharacters(
                    in: .whitespacesAndNewlines).isEmpty else {
                    skippedEmpty += 1; continue
                }
                guard ids.count < 24 else { overflow += 1; continue }
                projects[i].nodes[ni].status = .queued
                projects[i].nodes[ni].progress = 0
                projects[i].nodes[ni].errorMessage = nil
                ids.append(n.id); titles.append(n.title)
            }
            guard !ids.isEmpty else {
                throw AgentTools.ArgError(message: "没有可批量生成的节点（已生成的 \(skippedDone) 个不会重复生成，提示词为空 \(skippedEmpty) 个，其余已在生成中）")
            }
            projects[i].updatedAt = Date()
            var note = "异步批量生成已触发，不要声称已经生成完成"
            if overflow > 0 {
                note += "；单批上限 24 个，还有 \(overflow) 个没排上，下一批再生成"
            }
            return done("已开始批量生成 \(ids.count) 个节点（并发上限 3，画布上看进度）"
                        + (skippedDone > 0
                           ? "，已生成的 \(skippedDone) 个跳过不重复生成" : "")
                        + (overflow > 0 ? "，还有 \(overflow) 个超单批上限未排" : ""),
                        ["queued": titles, "count": ids.count,
                         "skipped_done": skippedDone,
                         "skipped_empty_prompt": skippedEmpty,
                         "overflow_not_queued": overflow,
                         "note": note],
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
                    // Duplicate clips are legitimate editing (same
                    // shot twice); the summary reports added count
                    // so a repeated all_shots is visible, not silent.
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
                    message: "「\(node.title)」是\(node.kind.label)节点，不能加入时间线（视频/图片/音频/文本字幕/分镜脚本可以）")
            }
            projects[i].updatedAt = Date()
            let noSource = (node.kind == .video || node.kind == .image)
                && !node.hasResult && node.referenceFile == nil
            return done("已把「\(node.title)」加入时间线（新增 \(added) 个片段）"
                        + (noSource
                           ? "，但这个节点还没生成素材，导出前要先生成" : ""),
                        ["node": node.title, "added_clips": added,
                         "has_source": !noSource,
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

        case "export_project":
            let i = try requireCurrent()
            let project = projects[i]
            let assets = ProjectPackage.referencedFiles(project).count
            return done("正在打包工程包（\(project.nodes.count) 个节点、\(assets) 个本地素材），打包好会弹出分享面板",
                        ["project": project.name,
                         "nodes": project.nodes.count,
                         "subjects": project.subjects.count,
                         "local_assets": assets,
                         "format": "zip（project.json + assets/ + 桌面 projects.json）",
                         "note": "打包与分享面板由 App 随后执行，结果以工具卡为准；不要声称已经保存好"],
                        packageProject: project.id)

        case "set_favorite":
            let i = try requireCurrent()
            let node = try resolveNode(
                try AgentTools.reqString(args, "node"), in: projects[i])
            guard let ni = projects[i].nodes.firstIndex(
                where: { $0.id == node.id })
            else { throw AgentTools.ArgError(message: "节点不存在") }
            let target: Bool
            if args["favorite"] != nil {
                target = AgentTools.optBool(args, "favorite")
            } else {
                target = !projects[i].nodes[ni].favorite
            }
            projects[i].nodes[ni].favorite = target
            projects[i].updatedAt = Date()
            return done(target ? "已收藏「\(node.title)」"
                               : "已取消收藏「\(node.title)」",
                        ["node": node.title, "favorite": target])

        case "save_to_subject":
            let i = try requireCurrent()
            let node = try resolveNode(
                try AgentTools.reqString(args, "node"), in: projects[i])
            guard node.kind == .image else {
                throw AgentTools.ArgError(
                    message: "「\(node.title)」是\(node.kind.label)节点，只有图片节点能存为主体卡")
            }
            guard node.hasResult || node.referenceFile != nil else {
                throw AgentTools.ArgError(
                    message: "「\(node.title)」还没有图片，先生成或上传参考图再存为主体卡")
            }
            if projects[i].subjects.contains(where: {
                $0.name == node.title
            }) {
                throw AgentTools.ArgError(
                    message: "主体「\(node.title)」已经存在，提示词里直接 @\(node.title) 引用")
            }
            return done("正在把「\(node.title)」存为主体卡，之后提示词里 @\(node.title) 引用",
                        ["node": node.title,
                         "note": "异步保存参考图并建卡，不要声称已经完成"],
                        subjectSaveNode: node.id)

        case "list_skills":
            let category = AgentTools.optString(args, "category")
            let shown = skills.filter {
                category == nil || $0.category == category
            }
            guard !shown.isEmpty else {
                let cats = Array(Set(skills.map { $0.category })).sorted()
                throw AgentTools.ArgError(
                    message: "没有「\(category ?? "")」分类的技能，可选分类：\(cats.joined(separator: "、"))")
            }
            let activeName = skills.first(where: {
                $0.id == activeSkillID
            })?.name
            let enabledCount = skills.filter { $0.enabled }.count
            return done("共 \(skills.count) 个技能（启用 \(enabledCount) 个）、\(workflows.count) 个工作流模板、\(CaseCatalog.builtin.count) 个案例"
                        + (activeName.map { "，当前技能「\($0)」" } ?? "，未设当前技能"),
                        ["skills": shown.map { skill in
                            ["id": skill.id, "name": skill.name,
                             "category": skill.category,
                             "desc": skill.desc,
                             "enabled": skill.enabled,
                             "active": skill.id == activeSkillID,
                             "builtin": skill.builtin] as [String: Any]
                         },
                         "workflows": workflows.map { wf in
                            ["id": wf.id, "name": wf.name,
                             "category": wf.category, "desc": wf.desc,
                             "nodes": wf.effectiveNodeCount,
                             "builtin": wf.builtin] as [String: Any]
                         },
                         "cases": CaseCatalog.builtin.map { item in
                            ["name": item.name, "category": item.category,
                             "desc": item.desc] as [String: Any]
                         },
                         "active_skill": activeName ?? "",
                         "note": "apply_skill 设当前技能，apply_workflow 套模板到画布；案例在助手页「案例库」里点「让 Agent 照着做」或「导入同款画布」"])

        case "apply_skill":
            if AgentTools.optBool(args, "clear") {
                activeSkillID = nil
                return done("已取消当前技能",
                            ["active_skill": "",
                             "note": "下一条消息起不再附带技能提示词"],
                            skillCleared: true)
            }
            let ref = try AgentTools.reqString(args, "skill")
            guard let skill = SkillStore.find(ref, in: skills) else {
                throw AgentTools.ArgError(
                    message: "找不到技能「\(ref)」。可用：\(skills.map { $0.name }.joined(separator: "、"))")
            }
            activeSkillID = skill.id
            return done("已设当前技能「\(skill.name)」（\(skill.category)）"
                        + (skill.enabled ? "" : "（原本是停用状态，已一并启用）")
                        + "，下一条消息起按它的方法工作",
                        ["skill": skill.name, "category": skill.category,
                         "desc": skill.desc,
                         "note": "技能提示词从下一条消息起附带，不要声称本轮已经按它执行"],
                        appliedSkill: skill.id)

        case "apply_workflow":
            let ref = try AgentTools.reqString(args, "workflow")
            guard let template = SkillStore.findWorkflow(
                ref, in: workflows) else {
                throw AgentTools.ArgError(
                    message: "找不到工作流「\(ref)」。可用：\(workflows.map { $0.name }.joined(separator: "、"))")
            }
            let targetIndex: Int
            var createdID: UUID? = nil
            if AgentTools.optBool(args, "new_project") {
                let name = AgentTools.optString(args, "project_name")
                    ?? template.name
                var timeline = TimelineDoc.default
                timeline.aspectRatio = ParamCompat
                    .sanitizeAspect(defaultAspect)
                let project = Project(
                    name: name, timeline: timeline,
                    aspectRatio: timeline.aspectRatio)
                projects.insert(project, at: 0)
                currentProjectID = project.id
                createdID = project.id
                targetIndex = 0
            } else {
                targetIndex = try requireCurrent()
            }
            guard template.effectiveNodeCount > 0 else {
                throw AgentTools.ArgError(
                    message: "工作流「\(template.name)」里没有可建的节点（模板是空的）")
            }
            let existing = projects[targetIndex]
            let ox = existing.nodes.map { $0.x }.min() ?? 40
            let oy = existing.nodes.isEmpty
                ? 60 : (existing.nodes.map { $0.y }.max() ?? 0) + 340
            var (group, members, conns) = template.instantiate(
                offsetX: ox, offsetY: oy)
            group.title = SkillStore.uniqueTitle(
                group.title,
                existing: existing.nodes.map { $0.title })
            var nodes = members
            // Builtin templates carry a default 9:16; the user's
            // composer ratio wins. Custom templates keep theirs.
            if template.builtin {
                for ni in nodes.indices
                where nodes[ni].kind == .image
                    || nodes[ni].kind == .video {
                    nodes[ni].aspectRatio = ParamCompat
                        .sanitizeAspect(defaultAspect)
                    if let first = referenceFiles.first,
                       nodes[ni].referenceFile == nil {
                        nodes[ni].referenceFile = first
                    }
                }
            }
            let newCards = SkillStore.linkSubjects(
                nodes: &nodes, existing: existing.subjects)
            projects[targetIndex].subjects.append(contentsOf: newCards)
            projects[targetIndex].nodes.append(group)
            projects[targetIndex].nodes.append(contentsOf: nodes)
            projects[targetIndex].connections.append(contentsOf: conns)
            projects[targetIndex].updatedAt = Date()
            return done("已把工作流「\(template.name)」套进项目「\(projects[targetIndex].name)」：\(nodes.count) 个节点成组，改好提示词后可运行分组或逐个生成",
                        ["workflow": template.name,
                         "project": projects[targetIndex].name,
                         "group": group.title,
                         "nodes": nodes.map { $0.title },
                         "note": "只建了节点没有触发生成；用户确认后用 run_workflow 运行整组"],
                        created: createdID)

        case "run_workflow":
            let i = try requireCurrent()
            let project = projects[i]
            var memberIDs: Set<UUID> = []
            if let groupRef = AgentTools.optString(args, "group") {
                let group = try resolveNode(groupRef, in: project)
                guard group.kind == .group else {
                    throw AgentTools.ArgError(
                        message: "「\(group.title)」不是分组节点，run_workflow 的 group 要传分组标题，或用 nodes 传节点列表")
                }
                memberIDs = Set(project.nodes
                    .filter { $0.groupID == group.id }.map { $0.id })
                guard !memberIDs.isEmpty else {
                    throw AgentTools.ArgError(
                        message: "分组「\(group.title)」还没有成员节点")
                }
            } else if let rawNodes = args["nodes"] as? [Any],
                      !rawNodes.isEmpty {
                for raw in rawNodes {
                    guard let ref = raw as? String else { continue }
                    let node = try resolveNode(ref, in: project)
                    if node.kind == .group {
                        for member in project.nodes
                        where member.groupID == node.id {
                            memberIDs.insert(member.id)
                        }
                    } else {
                        memberIDs.insert(node.id)
                    }
                }
                guard !memberIDs.isEmpty else {
                    throw AgentTools.ArgError(message: "nodes 里没有可运行的节点")
                }
            } else {
                memberIDs = Set(project.nodes.map { $0.id })
            }
            let candidates = project.nodes.filter {
                memberIDs.contains($0.id) && $0.kind.isGeneratable
                    && $0.status != .done
                    && $0.status != .running && $0.status != .queued
            }
            let runnable = candidates.filter {
                !$0.prompt.trimmingCharacters(
                    in: .whitespacesAndNewlines).isEmpty
            }
            let emptyPrompt = candidates.count - runnable.count
            guard !runnable.isEmpty else {
                throw AgentTools.ArgError(
                    message: emptyPrompt > 0
                        ? "没有可运行的节点：\(emptyPrompt) 个节点提示词是空的，先补提示词"
                        : "没有需要生成的节点（都已完成或正在生成中）")
            }
            let memberConns = project.connections.filter {
                memberIDs.contains($0.from) && memberIDs.contains($0.to)
            }
            let hasCycle = SkillStore.hasCycle(
                nodes: project.nodes.filter { memberIDs.contains($0.id) },
                connections: memberConns)
            let waves = SkillStore.waves(
                nodes: project.nodes.filter { memberIDs.contains($0.id) },
                connections: project.connections.filter {
                    memberIDs.contains($0.from) && memberIDs.contains($0.to)
                },
                // Runner resets failed members to idle before
                // planning; mirror that so the wave count matches.
                statuses: Dictionary(
                    uniqueKeysWithValues: project.nodes.map {
                        ($0.id, $0.status == .failed
                            && memberIDs.contains($0.id)
                            ? GenStatus.idle : $0.status)
                    }))
            return done("已开始运行工作流：\(runnable.count) 个节点按连线分 \(max(1, waves.count)) 批生成（画布上看进度，上游失败会跳过下游）"
                        + (emptyPrompt > 0
                           ? "，\(emptyPrompt) 个提示词为空的节点跳过" : "")
                        + (hasCycle
                           ? "；注意连线里有环，环内节点会同批生成、拿不到上游结果" : ""),
                        ["nodes": runnable.map { $0.title },
                         "waves": waves.count,
                         "skipped_empty_prompt": emptyPrompt,
                         "has_cycle": hasCycle,
                         "note": "异步运行已触发，不要声称已经生成完成"],
                        workflowRunProject: project.id,
                        workflowRunNodes: Array(memberIDs))

        case "create_director":
            let i = try requireCurrent()
            let template = AgentTools.optString(args, "template") ?? "客厅"
            guard DirectorScene.templates.contains(template) else {
                throw AgentTools.ArgError(
                    message: "template 必须是 \(DirectorScene.templates.joined(separator: " / "))，收到「\(template)」")
            }
            let names = (args["characters"] as? [Any] ?? [])
                .compactMap { $0 as? String }
            let scene = DirectorScene.make(template: template,
                                           characterNames: names)
            let title = AgentTools.optString(args, "title")
                ?? "导演台 · \(template)"
            let pos = Self.nextPosition(kind: .director,
                                        in: projects[i])
            let node = CanvasNode(
                kind: .director, title: title,
                prompt: DirectorExport.shotListText(scene: scene),
                x: Double(pos.x), y: Double(pos.y),
                directorJSON: scene.jsonString())
            projects[i].nodes.append(node)
            projects[i].updatedAt = Date()
            return done("已建导演台「\(title)」：\(scene.summary)",
                        ["node": nodeDict(node),
                         "shot_list": DirectorExport.shotListText(
                             scene: scene),
                         "note": "用户点开节点摆角色/调机位，可导出首帧参考图"])

        case "mcp_call":
            let server = try AgentTools.reqString(args, "server")
            let toolName = try AgentTools.reqString(args, "tool")
            guard mcpServerNames.contains(server) else {
                throw AgentTools.ArgError(
                    message: mcpServerNames.isEmpty
                        ? "还没配置外部 MCP 服务器（「我的 → MCP」里添加），不能调用"
                        : "没有叫「\(server)」的 MCP 服务器，已配置：\(mcpServerNames.joined(separator: "、"))")
            }
            let arguments = args["arguments"] as? [String: Any] ?? [:]
            return done("调用 MCP「\(server)」的 \(toolName)…",
                        ["server": server, "tool": toolName,
                         "note": "异步调用中，结果随后返回"],
                        mcpServer: server, mcpTool: toolName,
                        mcpArguments: AgentTools.jsonString(arguments))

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
    var failedCount: Int = 0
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
