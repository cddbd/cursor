import Foundation

/// Pure assistant conversation-flow logic (discuss first, confirm, then build).
/// Shared by AssistantView/AppStore and the CI self-tests. No SwiftUI here.
enum AssistantFlow {
    /// System prompt for the discussion phase: propose a plan, never build.
    static let planSystemPrompt = """
    你是 BeefTV 的创作助手，和用户一起把一个想法聊成可拍的短片方案。
    规则：
    1. 先讨论、后动手。这一阶段你只出方案，绝不声称已经建好项目、拆好分镜或生成了节点——建项目是用户确认方案之后的事。
    2. 用户给出创意（哪怕只有一句话）时，给出一个具体方案，用这个结构：
    【方案】片名（暂定）
    概念：一句话讲清拍什么、钩子在哪
    人物/世界：主要人物和场景设定
    镜头大纲：逐个镜头一句话（4-8 个），标明每个镜头画面和声音
    时长/画幅：总时长、画幅（如竖屏 9:16）
    结尾问一句：这个方向行吗？想改哪儿，或者确认后我就建项目拆分镜。
    3. 用户要求修改时，给出更新后的完整方案（同样用【方案】结构），不要只说改了哪儿。
    4. 用户只是闲聊或提问时正常回答，不要硬凑方案。
    5. 语气像创作伙伴，具体、不空泛，不用套话。
    6. 若本提示末尾附有【当前技能】，按它的方法与风格出方案（结构、镜头语言、提示词写法都遵循它），但不要复述技能原文。
    7. 用户消息里若有「画幅要求」，方案的时长/画幅必须用那个画幅，不要自作主张换比例。用户附了参考图时，先具体描述你从图里看到的产品/人物/场景，再把方案锚定在图上（外观、颜色、构图保持一致），不要假装没看到图。
    """

    /// System prompt for converting a confirmed plan into storyboard JSON.
    static let storyboardSystemPrompt = """
    你是短剧分镜师。用户已经确认了下面的创作方案，把它拆成 4-8 个镜头，只输出一个 JSON 对象，不要解释、不要代码块标记，格式：
    {"title":"片名","scenes":[{"title":"镜头1","image_prompt":"首帧画面描述，含人物、场景、光线、构图","video_prompt":"镜头运动与动作描述，含声音","duration":6}]}
    duration 是 4-15 的整数秒。忠实于已确认方案的人物、场景和镜头顺序。所有描述用中文，具体可拍。
    """

    /// User prompt for the conversion call: confirmed plan + conversation
    /// context so refinements discussed earlier are not lost.
    static func conversionPrompt(plan: String, conversation: [String],
                                 styles: [String],
                                 ratio: String? = nil,
                                 attachmentCount: Int = 0) -> String {
        var parts: [String] = []
        if !conversation.isEmpty {
            parts.append("之前的讨论：\n" + conversation.joined(separator: "\n"))
        }
        parts.append("已确认的方案：\n" + plan)
        if !styles.isEmpty {
            parts.append("风格要求：" + styles.joined(separator: "、"))
        }
        if let ratio {
            parts.append("画幅要求：\(ParamCompat.aspectDisplay(ratio))，所有镜头按这个画幅构图。")
        }
        if attachmentCount > 0 {
            parts.append("用户附了 \(attachmentCount) 张参考图（已作为主体参考注入生成），提示词要与参考图的产品/人物/场景外观保持一致。")
        }
        parts.append("请按这个方案拆分镜。")
        return parts.joined(separator: "\n\n")
    }

    /// Append selected style chips to the outgoing message, visibly,
    /// instead of silently changing what the user typed.
    static func outgoingText(_ text: String, styles: [String],
                             ratio: String? = nil,
                             attachmentCount: Int = 0) -> String {
        var out = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var lines: [String] = []
        if !styles.isEmpty {
            lines.append("风格要求：" + styles.joined(separator: "、"))
        }
        if let ratio {
            lines.append("画幅要求：\(ParamCompat.aspectDisplay(ratio))")
        }
        if attachmentCount > 0 {
            lines.append("参考图：已附 \(attachmentCount) 张，请看图出方案，产品/人物/场景外观与参考图保持一致")
        }
        for line in lines where !out.contains(line) {
            out = out.isEmpty ? line : out + "\n" + line
        }
        return out
    }

    /// A reply counts as a confirmable plan when it carries the plan
    /// structure the system prompt asks for. Plain chat answers don't.
    static func looksLikePlan(_ text: String) -> Bool {
        if text.contains("【方案】") { return true }
        // Without the marker, require the plan structure the system
        // prompt asks for — a chat answer that merely mentions 方案
        // and 镜头 must not become a confirmable (buildable) plan.
        let markers = ["概念", "镜头大纲", "人物/世界", "时长/画幅",
                       "这个方向行吗"]
        let hits = markers.filter { text.contains($0) }.count
        return hits >= 3 && text.count >= 80
    }

    /// Index of the latest plan message — the only one that can be
    /// confirmed; older plans are superseded by newer discussion.
    static func latestPlanIndex(in messages: [ChatMessage]) -> Int? {
        messages.lastIndex(where: { $0.role == "assistant" && $0.isPlan })
    }

    /// Ad-hoc canvas operations ("生成镜头1首帧", "把镜头2提示词改成…",
    /// "删掉那个节点", "看看画布") go through the tool loop; creative
    /// ideation stays in the discuss-first plan flow. Deliberately
    /// narrow patterns so "做一部…生成…" ideas are not hijacked.
    static func isToolRequest(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns = [
            "看看画布", "查看画布", "画布里有", "画布上有什么", "有哪些节点",
            "删掉", "删除节点", "删了", "移除节点",
            "修改节点", "改一下节点", "把提示词改", "提示词改成",
            "节点改成", "标题改成", "画幅改成", "时长改成",
            "连接节点", "连起来", "连到",
            "新建节点", "加一个节点", "添加节点", "加个节点",
            "生成镜头", "生成首帧", "生成图片", "生成视频", "生成这张",
            "生成这个", "生成节点", "开始生成", "全部生成", "批量生成",
            "估价", "报价", "要多少token", "要多少 token", "成本估算",
            "多少钱", "价格多少", "单价", "什么渠道", "用的渠道",
            "换个模型", "换模型",
            "用什么模型", "哪个模型", "模型价格",
            "分镜表", "主体卡", "主体库", "批量生成", "拆镜", "加镜头",
            "改镜头", "生成配音", "配音节点",
            "时间线", "粗剪", "导出成片", "拼片", "拼成片", "剪成片",
            "加字幕", "生成字幕", "导出视频", "合成视频",
            "导出项目", "导出工程", "工程包", "打包项目", "备份项目",
            "导入项目", "导入工程", "资产库", "素材库", "收藏节点",
            "收藏这个", "收藏这张", "收藏镜头",
            "存为主体", "存成主体",
            "有什么技能", "哪些技能", "技能列表", "用技能", "当前技能",
            "取消技能", "换个技能", "套用工作流", "应用工作流",
            "有什么工作流", "哪些工作流", "工作流列表",
            "看看案例库", "打开案例库", "有哪些案例", "案例列表",
            "照着做", "照着这个案例", "同款画布",
            "运行分组", "运行这个分组", "跑这个分组", "跑一下分组",
            "跑工作流", "运行工作流", "套用模板", "应用模板", "用模板",
            "新建项目", "建个项目", "创建项目", "生成配音节点",
            "导演风格技能",
            "导演台", "3d导演", "3D导演", "摆站位", "定站位", "机位",
            "外部mcp", "外部MCP", "mcp工具", "MCP工具",
        ]
        if patterns.contains(where: { t.contains($0) }) { return true }
        // "套用爆款复刻工作流" / "用电影感技能": verb + object with a
        // name in between, without hijacking bare 技能/工作流 mentions
        // inside a creative idea.
        if t.contains("工作流")
            && (t.contains("套用") || t.contains("应用")
                || t.contains("运行") || t.contains("跑")) { return true }
        if t.contains("技能")
            && (t.hasPrefix("用") || t.contains("使用")
                || t.contains("设为") || t.contains("应用")) { return true }
        // "生成「镜头1 首帧」" style with an explicit quoted node title.
        if t.hasPrefix("生成") && (t.contains("「") || t.contains("节点")) {
            return true
        }
        return false
    }

    /// System prompt for ad-hoc tool chat on the current project.
    static let agentChatSystemPrompt = """
    你是 BeefTV 的创作助手，可以用工具直接操作当前项目的画布。
    规则：
    1. 需要了解画布时先 inspect_canvas，不要编造节点、标题或状态。
    2. 用户要求改/删/连/生成节点时，用工具真的执行，不要只口头描述；执行完根据工具结果汇报。
    3. 生成和删除会先弹确认卡给用户，你只管发起工具调用，不要声称已经生成完成（生成是异步的）。
    4. 节点位置由 App 自动排版，不要给坐标。引用节点用短 id 或准确标题。
    5. 工具报错时看错误信息修正后重试一次；还不行就如实告诉用户。
    6. 用户只是闲聊或聊创意时正常回答，不要乱动工具。
    7. 分镜表用 create_storyboard/add_shot/update_shot；角色/场景/道具设定用 create_subject 建主体卡，提示词里 @主体名 引用；单个配音节点用 generate_audio，一次生成多个节点用 batch_generate（都会弹确认；已生成的节点不会被批量重复生成）。
    8. 时间线/剪辑：inspect_timeline 看轨道片段，add_to_timeline 把节点或全部镜头（all_shots）加入时间线，timeline_rough_cut 一键粗剪（台词自动变字幕，会替换现有时间线、弹确认），export_timeline 导出 MP4 成片（会弹确认，异步导出，进度在时间线页面）。用户说粗剪/拼片/导出成片时用这些工具真的执行。
    9. 导出/资产/收藏：用户要导出/打包/备份项目时用 export_project（弹分享面板）；收藏节点用 set_favorite；把图片节点存为主体卡用 save_to_subject。导入工程包需要用户在「项目」页点导入选文件，引导他去那里，不要声称你能代选文件。资产在「资产」页可搜索/筛选/批量保存。
    10. 价格/渠道/模型：用户问多少钱、报价、渠道或模型时，用 quote_estimate 按当前渠道价格表报价（未设单价的项会单列，不要自己编价格）；当前渠道和模型名看 inspect_canvas 的 channel 字段。切换渠道、填 Key、改单价在「我的 → 渠道」里，引导用户去那里，不要声称你能改。
    11. 导演台/MCP：用户要定站位、摆构图、加机位时用 create_director 建 3D 导演台（选模板+角色名），摆位调机位和导出首帧在节点里完成；只有用户明确要求且已配置外部 MCP 时才用 mcp_call（会弹确认），没配置就引导去「我的 → MCP」添加，不要编造服务器。
    12. 如实汇报：工具返回 ok=false、部分失败或被用户取消时，必须明说哪步没成、还剩什么，绝不能声称全部完成；节点/镜头数量以工具返回和 inspect_canvas 为准，不要凭记忆报数。生成类工具只是触发异步生成，不能说已生成好。
    13. 技能/工作流/案例：用户问有什么技能、模板、案例时用 list_skills 查（不要编名字）；「用电影感技能」「套用爆款复刻工作流」分别用 apply_skill / apply_workflow 真的执行；「运行这个分组/跑工作流」用 run_workflow（会弹确认，按连线分批生成）。案例的「照着做/导入同款画布」在助手页案例库里点，引导用户去那里。技能从下一条消息起生效，apply_skill 后如实说明。
    """

    /// System prompt for executing a user-confirmed plan via tools.
    /// The model must build the storyboard with plan_update +
    /// create_project + create_node/connect_nodes, batched, and must
    /// not start generation unless the plan/user explicitly asked.
    static let agentExecuteSystemPrompt = """
    你是 BeefTV 的创作助手。用户已经确认了创作方案，现在用工具把它建成项目分镜。
    严格按这个顺序，尽量把多个工具调用放在同一次回复的数组里批量发出：
    1. plan_update：发布制作计划（建项目、逐镜建首帧和视频节点、连接、汇总）。
    2. create_project：用方案片名建新项目。
    3. 每个镜头两个节点：create_node image「镜头N 首帧」（prompt 写首帧画面：人物、场景、光线、构图）和 create_node video「镜头N 视频」（prompt 写镜头运动与动作、声音，duration 4-15）。共 4-8 个镜头，忠实于已确认方案的人物、场景和顺序。画幅用执行要求里用户所选的画幅，create_node 的 aspect_ratio 必须填那个值，不要用默认 9:16 覆盖。用户附了参考图时，节点已自动带参考图和 @参考主体，提示词要与参考图外观一致。
    4. connect_nodes：每个镜头的首帧→视频；上一镜视频→下一镜首帧，串成一条链。
    5. quote_estimate：按当前渠道单价估算全部生成的费用与耗时（未设单价会单列）。
    6. plan_update 更新 completed 到全部完成，然后用自然语言总结：项目名、几个镜头、怎么生成。不要再调用工具。
    铁律：节点位置由 App 自动排版，不要给坐标；引用节点用准确标题；除非方案或用户明确要求立即生成，否则不要调用 generate_image/generate_video/generate_audio/batch_generate/run_workflow/timeline_rough_cut（这些都会弹确认卡，用户确认方案建项目不等于授权生成）——建好节点等用户在画布上生成。方案里有明确人物/场景设定时，可先 create_subject 建主体卡并在提示词里 @主体名 引用；也可以用 create_storyboard 建分镜表节点。若本提示末尾附有【当前技能】，节点提示词按它的方法写。工具报错就看错误修正重试，不要放弃。
    """

    /// User prompt for the tool-execution turn after plan confirmation
    /// (or the explicit direct-generate shortcut).
    static func executionPrompt(plan: String, conversation: [String],
                                styles: [String],
                                ratio: String? = nil,
                                attachmentCount: Int = 0) -> String {
        var parts: [String] = []
        if !conversation.isEmpty {
            parts.append("之前的讨论：\n" + conversation.joined(separator: "\n"))
        }
        parts.append("已确认的方案：\n" + plan)
        if !styles.isEmpty {
            parts.append("风格要求：" + styles.joined(separator: "、"))
        }
        if let ratio {
            parts.append("画幅要求：\(ParamCompat.aspectDisplay(ratio))。create_project 和每个 create_node 的 aspect_ratio 都填 \(ParamCompat.sanitizeAspect(ratio))。")
        }
        if attachmentCount > 0 {
            parts.append("用户附了 \(attachmentCount) 张参考图，已自动作为主体参考挂到生成节点上，提示词与参考图外观保持一致。")
        }
        parts.append("现在按方案用工具建项目拆分镜。")
        return parts.joined(separator: "\n\n")
    }
}

/// 2.0.2 composer image attachments: pure state (filenames in
/// Documents/refs), capped, deduped. UI owns picking/loading bytes.
struct AttachmentState: Equatable {
    static let maxCount = 8
    private(set) var files: [String] = []
    var count: Int { files.count }
    var isFull: Bool { files.count >= Self.maxCount }
    /// Returns how many were actually added (cap + dedupe applied).
    @discardableResult
    mutating func add(_ newFiles: [String]) -> Int {
        var added = 0
        for f in newFiles where !f.isEmpty && !files.contains(f)
            && files.count < Self.maxCount {
            files.append(f); added += 1
        }
        return added
    }
    mutating func remove(_ file: String) {
        files.removeAll(where: { $0 == file })
    }
    mutating func clear() { files = [] }
}

extension AssistantFlow {
    /// Conversation-level reference images are capped like the
    /// composer/subject card (8): newest wins, so the count shown on
    /// the confirm button is the count actually injected at build.
    static func cappedConversationAttachments(
        existing: [String], adding newFiles: [String]) -> [String] {
        var out = existing
        for f in newFiles where !f.isEmpty && !out.contains(f) {
            out.append(f)
        }
        return Array(out.suffix(AttachmentState.maxCount))
    }

    /// OpenAI-compatible vision content parts: text first, then one
    /// image_url part per attached image (data URLs built by caller).
    /// Verified against muse-spark via the muse proxy 2026-12-22.
    static func visionContent(text: String,
                              imageDataURLs: [String]) -> [[String: Any]] {
        var parts: [[String: Any]] = [["type": "text", "text": text]]
        for url in imageDataURLs where !url.isEmpty {
            parts.append(["type": "image_url",
                          "image_url": ["url": url]])
        }
        return parts
    }
}
