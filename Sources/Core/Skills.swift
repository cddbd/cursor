import Foundation

/// Phase 6 pure logic: skills （技能）, workflow templates （工作流模板）,
/// case templates （案例库） and the group-as-workflow run planner.
/// Foundation only — no SwiftUI, no networking — so CI self-tests
/// exercise all of it before every IPA build. AppStore glue lives in
/// SkillsRuntime.swift; UI in SkillsView.swift.
///
/// Builtin skill prompts are written for this app (concise Chinese
/// working methods inspired by the desktop skill categories), not
/// copied from upstream skill texts.

// MARK: - Skill definition

struct SkillDef: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var category: String
    var desc: String
    var systemPrompt: String
    var tags: [String] = []
    var builtin: Bool = false
    var enabled: Bool = true

    init(id: String, name: String, category: String, desc: String,
         systemPrompt: String, tags: [String] = [],
         builtin: Bool = false, enabled: Bool = true) {
        self.id = id; self.name = name; self.category = category
        self.desc = desc; self.systemPrompt = systemPrompt
        self.tags = tags; self.builtin = builtin; self.enabled = enabled
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, category, desc, systemPrompt, tags, builtin, enabled
    }

    /// Tolerant decode: persisted custom skills survive field additions.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? nil ?? ""
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil ?? ""
        category = (try? c.decodeIfPresent(String.self, forKey: .category))
            ?? nil ?? "自定义"
        desc = (try? c.decodeIfPresent(String.self, forKey: .desc)) ?? nil ?? ""
        systemPrompt = (try? c.decodeIfPresent(String.self, forKey: .systemPrompt))
            ?? nil ?? ""
        tags = (try? c.decodeIfPresent([String].self, forKey: .tags)) ?? nil ?? []
        builtin = (try? c.decodeIfPresent(Bool.self, forKey: .builtin)) ?? nil ?? false
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? nil ?? true
    }
}

// MARK: - Workflow template

struct TemplateNode: Identifiable, Codable, Equatable {
    var key: String
    var kind: NodeKind
    var title: String
    var prompt: String = ""
    var dx: Double = 0
    var dy: Double = 0
    var duration: Int = 6
    var aspectRatio: String = "9:16"
    var directorJSON: String = ""   // Phase 7 director nodes
    var id: String { key }

    init(key: String, kind: NodeKind, title: String, prompt: String = "",
         dx: Double = 0, dy: Double = 0, duration: Int = 6,
         aspectRatio: String = "9:16", directorJSON: String = "") {
        self.key = key; self.kind = kind; self.title = title
        self.prompt = prompt; self.dx = dx; self.dy = dy
        self.duration = duration; self.aspectRatio = aspectRatio
        self.directorJSON = directorJSON
    }

    private enum CodingKeys: String, CodingKey {
        case key, kind, title, prompt, dx, dy, duration, aspectRatio
        case directorJSON
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = (try? c.decodeIfPresent(String.self, forKey: .key)) ?? nil ?? ""
        kind = (try? c.decodeIfPresent(NodeKind.self, forKey: .kind)) ?? nil ?? .text
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? nil ?? ""
        prompt = (try? c.decodeIfPresent(String.self, forKey: .prompt)) ?? nil ?? ""
        dx = (try? c.decodeIfPresent(Double.self, forKey: .dx)) ?? nil ?? 0
        dy = (try? c.decodeIfPresent(Double.self, forKey: .dy)) ?? nil ?? 0
        duration = (try? c.decodeIfPresent(Int.self, forKey: .duration)) ?? nil ?? 6
        aspectRatio = (try? c.decodeIfPresent(String.self, forKey: .aspectRatio))
            ?? nil ?? "9:16"
        directorJSON = (try? c.decodeIfPresent(String.self, forKey: .directorJSON)) ?? nil ?? ""
    }
}

struct TemplateConn: Codable, Equatable {
    var from: String   // TemplateNode.key
    var to: String
}

struct WorkflowTemplate: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var desc: String
    var category: String
    var nodes: [TemplateNode] = []
    var connections: [TemplateConn] = []
    var builtin: Bool = true

    init(id: String, name: String, desc: String, category: String,
         nodes: [TemplateNode] = [], connections: [TemplateConn] = [],
         builtin: Bool = true) {
        self.id = id; self.name = name; self.desc = desc
        self.category = category; self.nodes = nodes
        self.connections = connections; self.builtin = builtin
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, desc, category, nodes, connections, builtin
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? nil ?? ""
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil ?? ""
        desc = (try? c.decodeIfPresent(String.self, forKey: .desc)) ?? nil ?? ""
        category = (try? c.decodeIfPresent(String.self, forKey: .category))
            ?? nil ?? "自定义"
        nodes = (try? c.decodeIfPresent([TemplateNode].self, forKey: .nodes))
            ?? nil ?? []
        connections = (try? c.decodeIfPresent([TemplateConn].self, forKey: .connections))
            ?? nil ?? []
        builtin = (try? c.decodeIfPresent(Bool.self, forKey: .builtin)) ?? nil ?? false
    }

    /// Nodes instantiation will actually create (group frames and
    /// duplicate keys are skipped) — counts shown to the user/model
    /// must use this, not nodes.count.
    var effectiveNodeCount: Int {
        var keys: Set<String> = []
        for tn in nodes where tn.kind != .group { keys.insert(tn.key) }
        return keys.count
    }

    /// Pure instantiation at an offset: fresh node IDs, template
    /// connections rewired by key, and a group frame around the
    /// members （分组即工作流： the group is what later runs / saves).
    /// Group-kind template nodes are skipped (the frame replaces them).
    func instantiate(offsetX: Double, offsetY: Double)
        -> (group: CanvasNode, nodes: [CanvasNode], connections: [Connection]) {
        var idByKey: [String: UUID] = [:]
        var members: [CanvasNode] = []
        for tn in nodes where tn.kind != .group {
            if idByKey[tn.key] != nil { continue }
            let node = CanvasNode(
                kind: tn.kind, title: tn.title, prompt: tn.prompt,
                x: offsetX + tn.dx, y: offsetY + tn.dy,
                aspectRatio: tn.aspectRatio,
                duration: max(4, min(15, tn.duration)),
                scriptText: tn.kind == .storyboard ? tn.prompt : "",
                directorJSON: tn.directorJSON)
            idByKey[tn.key] = node.id
            members.append(node)
        }
        let conns: [Connection] = connections.compactMap { tc in
            guard let f = idByKey[tc.from], let t = idByKey[tc.to], f != t
            else { return nil }
            return Connection(from: f, to: t)
        }
        let minX = members.map { $0.x }.min() ?? offsetX
        let minY = members.map { $0.y }.min() ?? offsetY
        let maxX = (members.map { $0.x }.max() ?? offsetX) + 210
        let maxY = (members.map { $0.y }.max() ?? offsetY) + 250
        let group = CanvasNode(
            kind: .group, title: name,
            x: minX - 24, y: minY - 64,
            groupW: max(300, maxX - minX + 48),
            groupH: max(220, maxY - minY + 88))
        for i in members.indices { members[i].groupID = group.id }
        return (group, members, conns)
    }
}

// MARK: - Case template

struct CaseTemplate: Identifiable, Equatable {
    var id: String
    var name: String
    var category: String
    var desc: String
    /// Full preset prompt for 让 Agent 照着做 (fills the composer;
    /// deliberately free of tool-routing keywords so it lands in the
    /// discuss-first plan flow).
    var idea: String
    var style: String
    /// Builtin workflow instantiated by 导入同款画布.
    var workflowID: String

    /// Ratio named in the style line （横屏16:9 / 竖屏9:16）, so
    /// 照着做 / 导入同款 set the composer ratio instead of silently
    /// building at whatever ratio was previously selected.
    var suggestedAspect: String? {
        for ratio in ParamCompat.aspectOptions
        where style.contains(ratio) { return ratio }
        return nil
    }
}

// MARK: - Workflow run progress (published by AppStore)

struct WorkflowRunProgress: Equatable {
    var projectID: UUID
    var total: Int = 0        // generatable nodes in this run
    var done: Int = 0
    var failed: Int = 0
    var skipped: Int = 0
    var wave: Int = 0         // current wave, 1-based while running
    var running: Bool = false
    var message: String = ""
}

// MARK: - Builtin skills

enum SkillCatalog {
    static let categories = ["画布方法", "导演风格", "模型提示词",
                             "爆款复刻", "制作流程"]
    static let customCategory = "自定义"

    private static func s(_ id: String, _ name: String, _ category: String,
                          _ desc: String, _ prompt: String,
                          _ tags: [String]) -> SkillDef {
        SkillDef(id: id, name: name, category: category, desc: desc,
                 systemPrompt: prompt, tags: tags, builtin: true)
    }

    static let builtin: [SkillDef] = [
        // 画布方法
        s("canvas-storyboard-plan", "分镜规划", "画布方法",
          "把想法拆成可拍的镜头序列：钩子、节奏、衔接",
          "按分镜规划方法工作：先确认总时长与画幅，再把故事拆成4-8个镜头，每镜只讲一个动作或信息点；逐镜写清景别、主体动作、台词/声音与转场意图，镜头之间用动作或视线衔接。方案里标明每镜时长，首镜必须有钩子，末镜留记忆点；不堆空镜，删掉不推进剧情的镜头，用户没确认前只出方案不建节点。",
          ["分镜", "镜头", "节奏"]),
        s("canvas-node-organize", "节点组织", "画布方法",
          "画布节点命名、连线与分组的组织规范",
          "按节点组织规范操作画布：节点标题用「镜头N 首帧/视频/配音」这类可检索命名，同一镜头的图、视频、配音连成链，上一镜视频连下一镜首帧；相关节点打组并给组起业务名（如「钩子段」「产品段」），文字节点只放梗概与清单。改画布前先看现有节点与连线，不重复建同名节点，不留下无连线的孤儿生成节点。",
          ["画布", "分组", "连线"]),
        s("canvas-batch-strategy", "批量生成策略", "画布方法",
          "先试样后批量：控制返工与额度浪费",
          "按批量生成策略推进：先只生成1个代表性镜头试样（首帧+视频），确认画风、人物与运镜没问题再批量其余镜头；批量前逐个检查提示词非空、参考图连好、画幅时长一致，并先报价估算。失败节点只重试失败项，不整批重跑；下游依赖上游结果的节点等上游完成再生成，绝不并行乱序烧额度。",
          ["批量", "试样", "成本"]),
        s("canvas-climax-first", "高潮优先", "画布方法",
          "先打磨爆点镜头，再倒推铺垫与结尾",
          "按高潮优先方法创作：先找出全片最强的一个爆点镜头（反转、揭晓或情绪顶点），把它的首帧、动作与声音打磨到可直接生成；再向前倒推2-3个铺垫镜头（只给线索不剧透），向后顺接1个收尾镜头。方案顺序仍按成片时间排，但标注哪镜是高潮、铺垫各自埋什么，生成时也建议先做高潮镜验证效果。",
          ["高潮", "反转", "结构"]),
        // 导演风格
        s("director-cinematic", "电影感", "导演风格",
          "实拍电影质感：光影、景深与克制表演",
          "按电影感导演风格出方案与提示词：以实拍电影为参照，写清光源方向与色温（侧逆光、窗光、霓虹反射）、景深与焦段感、前景遮挡与纵深构图；表演克制、台词短，情绪靠停顿和眼神。画面描述避免「高清、精美」这类空词，换成具体的材质、天气与光影；色调全片统一并在方案里先声明。",
          ["电影", "光影", "质感"]),
        s("director-documentary", "纪录片", "导演风格",
          "真实感优先：观察式镜头与现场声",
          "按纪录片风格工作：观察式机位、手持轻微晃动、自然光与现场环境声优先，不摆拍不煽情；人物说自己的话，旁白只补背景不抢戏。镜头多用中近景跟拍与细节特写（手、工具、旧照片），转场靠声音先行。提示词里强调真实皮肤质感、生活痕迹与非演员感，避免广告式精致打光。",
          ["纪录", "真实", "跟拍"]),
        s("director-commercial", "广告片", "导演风格",
          "15秒卖点结构：钩子、演示、记忆点",
          "按广告片方法创作：前3秒用痛点或反差抓人，中间每镜只演示一个卖点并给出可见证据（对比、特写、数据字幕），结尾产品英雄镜头加一句可复述的广告语。画面高级干净、主体占画面中心，节奏明快、剪辑点踩音乐重拍；方案里逐镜标注卖点与字幕文案，不写无法拍出来的抽象功效。",
          ["广告", "卖点", "带货"]),
        s("director-mv", "MV", "导演风格",
          "音乐驱动：节拍剪辑与意象画面",
          "按MV方法创作：先定歌曲段落与节拍点，镜头长度服从音乐（副歌快切、主歌长镜），画面用意象与隐喻推进情绪而非讲完整故事；同一场景用景别与运镜变化制造层次，副歌处给标志性动作或定格。提示词写清灯光色彩、烟雾/雨滴等氛围介质与慢动作节点，方案标注每镜对应的歌词或节拍位置。",
          ["MV", "音乐", "节拍"]),
        s("director-anime", "动漫", "导演风格",
          "二次元画风与夸张表演的镜头语言",
          "按动漫风格创作：先锁定画风分支（日系赛璐璐、国漫水墨、美式卡通）并全片一致，人物比例、线条与上色方式写进每条提示词；表演可夸张（速度线、Q版反应、特效字），运镜多用推拉变焦与环绕。场景光影带绘画感而非照片感，避免混入写实皮肤与摄影术语，台词节奏贴合番剧式断句。",
          ["动漫", "二次元", "画风"]),
        s("director-gufeng", "古风", "导演风格",
          "东方美学：留白、衣纹与器物细节",
          "按古风导演风格创作：构图讲究留白与框景（门框、竹帘、月洞门），色彩以黛青、月白、朱砂等传统色克制搭配；服装写清形制与纹样，器物（玉佩、油纸伞、青瓷）承担叙事线索。动作放慢、衣袂与发丝带风，声音用古琴、雨声、更漏。台词半文半白、短句留白，避免现代词汇与现代物件穿帮。",
          ["古风", "仙侠", "东方"]),
        s("director-cyber", "赛博", "导演风格",
          "霓虹、雨夜与高科技低生活的反差",
          "按赛博风格创作：霓虹光污染、雨夜反光、雾气与全息界面构成画面基底，冷青与品红对撞，人物在巨型城市尺度下显渺小；道具写清义体、透明屏、老旧线缆等高科技与破败并存的细节。运镜多用低角度仰拍与穿楼飞行，声音用电子脉冲与雨声。避免只堆霓虹词，每镜要有一个具体的生活化动作落地。",
          ["赛博", "霓虹", "科幻"]),
        // 模型提示词
        s("prompt-image", "生图提示词", "模型提示词",
          "首帧/定妆图提示词的结构化写法",
          "按生图提示词规范写每条图片提示词：顺序为主体（谁、在做什么、表情）→场景与时代→光线与色调→构图与景别→质感词（胶片、皮肤纹理、材质）。一句只写一个画面瞬间，不写连续动作与镜头运动；人物外貌、服装、发型逐镜复用同一套描述保证一致。负面提示词只写要避免的具体问题，不堆通用词。",
          ["生图", "提示词", "首帧"]),
        s("prompt-video-camera", "生视频运镜", "模型提示词",
          "视频提示词：动作、运镜与声音分开写",
          "按生视频提示词规范写：先写主体连续动作（起势、过程、落点），再写单一明确运镜（推近、环绕、跟拍、固定）与速度，最后写声音（对白原文、环境声、音乐情绪）。一镜只给一个运镜指令，不叠加互相冲突的运动；时长与动作量匹配，4-6秒只做一个完整动作。首帧已定的外貌场景不重复描述，只写变化。",
          ["生视频", "运镜", "动作"]),
        s("prompt-first-frame", "首帧构图", "模型提示词",
          "首帧决定成败：主体位置与运动空间",
          "按首帧构图方法设计每个镜头的起始画面：主体位置服从后续运动方向（要往右走就留右侧空间），视线方向留白，前景/中景/背景三层齐全；竖屏优先上下纵深与大特写，横屏用左右调度。首帧不选动作最激烈的瞬间，选动作开始前一拍，方便视频模型自然展开；逐镜检查人物朝向与上一镜尾帧是否接得上。",
          ["首帧", "构图", "衔接"]),
        s("prompt-character-consistency", "角色一致性", "模型提示词",
          "跨镜不换脸：主体卡与描述复用",
          "按角色一致性方法工作：主要人物先建主体卡，锁定脸型、发型、服装、标志物四要素，每条提示词用@主体名引用并复用同一段外貌描述，不随手改词；换装或受伤等状态变化单独声明并从该镜起持续。发现某镜人物漂移时，只重做该镜并加强参考图，不推翻全片；方案阶段就列出人物设定表供用户确认。",
          ["一致性", "主体卡", "人物"]),
        // 爆款复刻
        s("viral-hook", "钩子结构", "爆款复刻",
          "前3秒决定完播：冲突前置与悬念缺口",
          "按钩子结构方法创作：开场3秒直接给冲突、反常或结果的一半（先给答案再讲过程），第一句台词或字幕必须制造信息缺口让人想看完；中段每15秒一个小钩子（新线索、新人物、新代价），结尾回收开场悬念并留评论话题。方案里单独标注钩子句与回收点，删掉任何「介绍背景」的慢热开场。",
          ["钩子", "完播", "短视频"]),
        s("viral-comeback", "逆袭短剧", "爆款复刻",
          "羞辱、亮牌、打脸的爽点排布",
          "按逆袭短剧方法创作：开场主角被当众羞辱或误判，压抑不超过全片三分之一；随后分三次亮牌（小反击、身份揭晓、终局清算），每次打脸对象与筹码升级，围观者反应镜头放大爽感。台词短、狠、带金句，结尾主角转身离开或坐上高位定格。方案逐镜标注爽点等级，避免一镜把底牌全亮完。",
          ["逆袭", "打脸", "爽剧"]),
        s("viral-suspense", "悬疑反转", "爆款复刻",
          "线索公平埋设，最后一镜翻盘",
          "按悬疑反转方法创作：先定真相与反转点，再倒推每镜埋一个可回看的线索（时间、影子、物件位置），线索必须公平可见但当时有合理解释；中段给一个假答案满足观众，最后一镜用新信息推翻它。色调与声音持续压迫，台词克制。方案里列线索清单并标注各自的误导解释与真实解释，防止反转靠耍赖。",
          ["悬疑", "反转", "线索"]),
        s("viral-product-ugc", "产品UGC", "爆款复刻",
          "真人手持口播带货的三拍公式",
          "按产品UGC方法创作：真人手持产品出镜，前3秒说痛点并亮产品，中段现场演示一个最强卖点（上手、对比、近景特写），结尾给价格锚点与行动指令。画面像手机实拍（轻微手持感、生活场景、自然光），台词口语化像跟朋友安利，不念广告词。多语种版本只换口播与字幕，画面与演示动作保持一致方便复用。",
          ["UGC", "带货", "口播"]),
        s("viral-talking-head", "口播精剪", "爆款复刻",
          "干口播变短视频：去气口、字幕与B-Roll",
          "按口播精剪方法处理：先通读口播稿删掉重复与口头禅，把长句拆成一口气一句，保留金句原话；每句标注字幕断句与强调词，抽象概念处规划B-Roll画面覆盖（数据、场景、演示），节奏上每5-8秒一个画面变化。方案输出精剪稿与B-Roll清单，注明哪些段落保留真人出镜建立信任、哪些切走画面。",
          ["口播", "精剪", "字幕"]),
        // 制作流程
        s("flow-script-breakdown", "剧本拆镜", "制作流程",
          "从剧本文本到镜头表的拆解规范",
          "按剧本拆镜规范工作：逐场拆分，台词不改字只断句，动作描写转成可拍画面；每镜估算时长（台词按每秒3-4字），标注人物、场景、道具与情绪转折。长对话拆正反打与反应镜头，心理活动转成可见行为或画外音。输出镜头表时保留原剧本场次顺序，拿不准的改动单独列出请用户确认，不擅自删戏。",
          ["剧本", "拆镜", "镜头表"]),
        s("flow-dialogue-voice", "台词配音", "制作流程",
          "台词可说性与配音情绪标注",
          "按台词配音方法工作：台词先过口语关——能一口气说完、符合人物身份、带潜台词而非解释剧情；逐句标注情绪、语速与停顿（如「压低声音，停顿后」），旁白与对白分开。配音节点一条台词一个节点方便重录，同一人物全片同一音色设定。方案里附台词表，字数与镜头时长对齐，超长台词先删词再拆镜。",
          ["台词", "配音", "声音"]),
        s("flow-subtitle-rhythm", "字幕节奏", "制作流程",
          "字幕断句、时长与强调词规范",
          "按字幕节奏规范处理：一条字幕一句话、单行不超过16字，断在语义停顿处；字幕出现与台词同步、停留至少1秒，关键词（数字、反转词、价格）单独强调。无台词段落用环境字幕或留白，不硬凑。输出时逐镜给字幕文案与起止意图，检查竖屏安全区不挡人脸与产品，繁简与标点全片统一。",
          ["字幕", "节奏", "文案"]),
        s("flow-review-check", "审片自检", "制作流程",
          "生成后逐镜验收：穿帮、漂移、音画同步",
          "按审片自检方法验收：逐镜核对人物是否换脸、服装道具是否跳变、手部与文字是否畸形、动作是否完整、声音与口型/画面是否同步、字幕有无错字。问题分三级：必须重做（换脸、穿帮）、可接受（轻微瑕疵）、优化项（构图更好）。只重做问题镜头并说明改哪句提示词，验收结论用清单呈现，不笼统说「都挺好」。",
          ["审片", "自检", "验收"]),
        s("flow-cost-control", "成本控制", "制作流程",
          "生成前报价、试样与止损规则",
          "按成本控制方法推进：任何批量生成前先报价（图/视频数量、单价、合计、未计价项单列），给出省钱版与效果版两个选项；先低清试样确认方向再出正片，同一镜头重试超过2次就停下来改提示词或换思路并告知用户。方案里标注哪些镜头值得花钱（高潮、封面）哪些可降级（过场、空镜），不擅自扩大生成规模。",
          ["成本", "报价", "预算"]),
    ]
}

// MARK: - Builtin workflows

enum WorkflowCatalog {
    private static func n(_ key: String, _ kind: NodeKind, _ title: String,
                          _ prompt: String, _ dx: Double, _ dy: Double,
                          _ duration: Int = 6) -> TemplateNode {
        TemplateNode(key: key, kind: kind, title: title, prompt: prompt,
                     dx: dx, dy: dy, duration: duration)
    }
    private static func c(_ from: String, _ to: String) -> TemplateConn {
        TemplateConn(from: from, to: to)
    }

    static let builtin: [WorkflowTemplate] = [
        WorkflowTemplate(
            id: "wf-viral-clone", name: "爆款复刻",
            desc: "拆参考片结构，换人物/产品重拍：钩子镜与高潮镜优先",
            category: "爆款复刻",
            nodes: [
                n("breakdown", .text, "参考片拆解",
                  "把参考爆款逐镜拆开：每镜时长、钩子句、动作、字幕、音乐点。标明哪镜是钩子、哪镜是高潮，复刻时只借结构不抄画面。", 0, 0),
                n("keyframe", .image, "定妆首帧",
                  "【换成你的主角】正面定妆：外貌、服装、标志物写全，背景是【场景】，竖版构图，自然光，写实摄影。", 280, 0),
                n("hook", .video, "钩子镜",
                  "开场3秒：主角【冲突动作】，镜头快速推近，台词「【钩子句】」，带环境声。", 560, 0, 5),
                n("climax", .video, "高潮镜",
                  "高潮一镜：【反转/揭晓动作】，慢动作起、正常速度落，围观反应带过，音乐在此处爆点。", 560, 320, 6),
                n("voice", .audio, "口播配音",
                  "【口播文案：一句钩子 + 一句卖点/悬念，口语化】", 840, 0),
                n("post", .text, "发布文案",
                  "标题（带悬念缺口）、话题标签3-5个、置顶评论问题。发布时间与封面帧建议写在这里。", 840, 320),
            ],
            connections: [c("breakdown", "keyframe"), c("keyframe", "hook"),
                          c("keyframe", "climax"), c("hook", "voice"),
                          c("climax", "post")]),
        WorkflowTemplate(
            id: "wf-product-ugc", name: "产品UGC多语种",
            desc: "一张产品图出真人手持口播，中/英/日三语种矩阵",
            category: "带货",
            nodes: [
                n("product", .image, "产品定妆首帧",
                  "真人手持【产品】对镜头微笑，生活场景【厨房/桌面】，产品占画面中心偏下，手机实拍感，自然光。先上传产品实拍图作参考。", 0, 160),
                n("zh", .video, "中文口播",
                  "手持产品说痛点→现场演示最强卖点→近景特写，台词口语化：「【中文口播稿】」，轻微手持感。", 300, 0, 10),
                n("en", .video, "英文口播",
                  "Same demo action, English voiceover: \"[English script]\", keep product close-up at the end.", 300, 320, 10),
                n("ja", .video, "日文口播",
                  "同じデモ動作、日本語ナレーション：「【日文口播稿】」、最後は商品のアップ。", 300, 640, 10),
                n("subs", .text, "多语种字幕文案",
                  "三语种字幕逐句对照表：每句≤16字，价格与卖点词标强调。发布时按地区换字幕轨。", 620, 320),
            ],
            connections: [c("product", "zh"), c("product", "en"),
                          c("product", "ja"), c("zh", "subs")]),
        WorkflowTemplate(
            id: "wf-talking-head", name: "口播精剪",
            desc: "口播稿→配音→B-Roll覆盖→字幕稿的精剪链",
            category: "口播",
            nodes: [
                n("script", .text, "口播稿（精剪版）",
                  "把原稿删重复、拆长句：一口气一句，金句保留原话。每句一行，标注停顿与强调词。", 0, 160),
                n("voice", .audio, "配音",
                  "【粘贴精剪后的口播全文】", 300, 0),
                n("broll-img", .image, "B-Roll首帧",
                  "【抽象概念对应的具体画面】，与口播内容对应，竖版构图，干净背景方便压字幕。", 300, 320),
                n("broll-vid", .video, "B-Roll视频",
                  "镜头缓慢推近，画面元素【动作】，无对白只留环境声，方便L-cut覆盖口播。", 600, 320, 6),
                n("subs", .text, "字幕稿",
                  "逐句字幕：单行≤16字，断在语义停顿处，数字与金句标强调，注明每句起止秒。", 600, 0),
            ],
            connections: [c("script", "voice"), c("script", "broll-img"),
                          c("broll-img", "broll-vid"), c("voice", "subs")]),
        WorkflowTemplate(
            id: "wf-drama-precheck", name: "微短剧预检",
            desc: "开拍前零成本体检：分镜硬门禁、首帧抽查、整改报告",
            category: "短剧",
            nodes: [
                n("board", .storyboard, "分镜脚本",
                  "粘贴剧本后AI拆镜，或手动逐镜填写画面/台词/提示词。预检通过前不要批量生成视频。", 0, 160),
                n("checklist", .text, "预检清单",
                  "逐项核对：钩子在3秒内？每镜时长与台词字数匹配？人物设定前后一致？敏感词与合规风险？画幅统一？", 320, 0),
                n("sample", .image, "首帧抽查",
                  "抽最难的一镜（多人/复杂场景）先出首帧验证：人物不换脸、场景对、构图留运动空间。", 320, 320),
                n("report", .text, "整改报告",
                  "汇总问题分三级：必须改（重做/改词）、可接受、优化项。改完再进批量生成。", 640, 160),
            ],
            connections: [c("board", "checklist"), c("board", "sample"),
                          c("checklist", "report"), c("sample", "report")]),
        WorkflowTemplate(
            id: "wf-person-swap", name: "单人物替换",
            desc: "原片关键帧 + 新人物定妆 → 替换成片 → 审片记录",
            category: "复刻",
            nodes: [
                n("original", .image, "原片关键帧",
                  "上传原片关键帧作参考，描述原画面：场景、机位、光线、人物站位（不描述原人物长相）。", 0, 0),
                n("person", .image, "新人物定妆",
                  "【新主角】定妆照：外貌、发型、服装、标志物写全，正面半身，背景干净，写实摄影。", 0, 320),
                n("result", .video, "替换成片",
                  "保持原机位与动作节奏，把人物换成定妆图主角：【动作描述】，光线与场景不变，带环境声。", 320, 160, 6),
                n("review", .text, "审片记录",
                  "逐帧看：脸是否漂移、边缘是否穿帮、光影是否贴合。不合格只重做问题段并记录改词。", 640, 160),
            ],
            connections: [c("original", "result"), c("person", "result"),
                          c("result", "review")]),
        WorkflowTemplate(
            id: "wf-firstframe-video", name: "首帧→视频标准链",
            desc: "创意→首帧→视频→配音→字幕的单镜标准链",
            category: "通用",
            nodes: [
                n("idea", .text, "创意梗概",
                  "一句话讲清这一镜拍什么、钩子在哪、情绪落点。", 0, 0),
                n("frame", .image, "镜头1 首帧",
                  "【主体+动作起始瞬间】，【场景】，【光线色调】，竖版构图，主体留运动方向空间，写实电影感。", 280, 0),
                n("video", .video, "镜头1 视频",
                  "镜头【推近/环绕/固定】，主体【连续动作】，台词「【台词】」，带环境声。", 560, 0, 6),
                n("voice", .audio, "配音",
                  "【台词或旁白原文】", 840, 0),
                n("subs", .text, "字幕",
                  "逐句字幕文案，单行≤16字，强调词标注。", 840, 320),
            ],
            connections: [c("idea", "frame"), c("frame", "video"),
                          c("video", "voice"), c("voice", "subs")]),
        WorkflowTemplate(
            id: "wf-subject-consistency", name: "主体卡一致性链",
            desc: "主体卡锁定人物，两镜首帧/视频全程@引用不换脸",
            category: "短剧",
            nodes: [
                n("subject", .subject, "主角",
                  "【主角设定：脸型、发型、服装、标志物】生成定妆图后存入主体卡参考图。", 0, 320),
                n("f1", .image, "镜头1 首帧",
                  "@主角 在【场景A】，【动作起始】，【光线】，竖版构图，写实电影感。", 300, 0),
                n("v1", .video, "镜头1 视频",
                  "@主角 【连续动作】，镜头缓慢推近，台词「【台词】」，带环境声。", 600, 0, 6),
                n("f2", .image, "镜头2 首帧",
                  "@主角 在【场景B】，服装与发型与镜头1完全一致，【动作起始】，竖版构图。", 300, 640),
                n("v2", .video, "镜头2 视频",
                  "@主角 【连续动作】，镜头环绕半圈，情绪【转折】，带环境声。", 600, 640, 6),
            ],
            connections: [c("subject", "f1"), c("f1", "v1"),
                          c("subject", "f2"), c("f2", "v2"), c("v1", "f2")]),
        WorkflowTemplate(
            id: "wf-storyboard-batch", name: "分镜表批量链",
            desc: "分镜表领衔，两镜首帧/视频 + 全片配音，适合整集批量",
            category: "短剧",
            nodes: [
                n("board", .storyboard, "分镜脚本",
                  "粘贴整集剧本AI拆镜；逐镜确认画面/台词/时长后再批量生成，先试样一镜。", 0, 320),
                n("f1", .image, "镜头1 首帧",
                  "【镜头1画面：人物、场景、光线、构图】竖版，写实电影感。", 320, 0),
                n("v1", .video, "镜头1 视频",
                  "【镜头1运动与动作】，台词「【台词】」，带环境声。", 620, 0, 6),
                n("f2", .image, "镜头2 首帧",
                  "【镜头2画面：与镜头1人物服装一致】竖版，写实电影感。", 320, 640),
                n("v2", .video, "镜头2 视频",
                  "【镜头2运动与动作】，台词「【台词】」，带环境声。", 620, 640, 6),
                n("voice", .audio, "全片旁白",
                  "【旁白全文，按镜头分段】", 620, 320),
            ],
            connections: [c("board", "f1"), c("f1", "v1"),
                          c("board", "f2"), c("f2", "v2"),
                          c("board", "voice")]),
    ]
}

// MARK: - Builtin cases

enum CaseCatalog {
    static let categories = ["短剧", "广告", "Vlog", "MV", "治愈", "悬疑"]

    static let builtin: [CaseTemplate] = [
        CaseTemplate(
            id: "case-comeback", name: "都市逆袭·年会打脸",
            category: "短剧", desc: "被当众羞辱的女主亮出大股东身份，三次打脸升级",
            idea: "做一部都市逆袭竖屏短剧：开场女主在公司年会被当众羞辱、被迫离职，3秒内亮出冲突；随后她亮出隐藏身份——新任大股东，逐个打脸。共6个镜头，节奏快、对白犀利、每镜头一个爽点，结尾她走进董事长办公室，留悬念。",
            style: "竖屏9:16 · 爽剧节奏", workflowID: "wf-firstframe-video"),
        CaseTemplate(
            id: "case-gufeng", name: "古风仙侠·桃花认错人",
            category: "短剧", desc: "白衣剑仙遇见与亡故师父容貌相同的少女",
            idea: "做一部古风仙侠竖屏短剧：白衣剑仙在桃花林中遇见与亡故师父容貌相同的少女，开场即认错人引发冲突；6个镜头推进试探、救人、发现她颈间与师父相同的玉佩，结尾她开口说出只有师父知道的称呼。画面唯美，云雾、落花、剑光，带古琴氛围声。",
            style: "竖屏9:16 · 古风唯美", workflowID: "wf-subject-consistency"),
        CaseTemplate(
            id: "case-earbuds", name: "降噪耳机15秒广告",
            category: "广告", desc: "嘈杂地铁戴上耳机，世界瞬间安静",
            idea: "做一条15秒竖屏产品广告片，产品是一款降噪耳机：开场嘈杂地铁里主角戴上耳机，世界瞬间安静；中间3个镜头快速展示降噪、续航、佩戴舒适三个卖点；结尾产品特写加一句广告语。画面高级、节奏明快，带电子音乐。",
            style: "竖屏9:16 · 高级产品感", workflowID: "wf-product-ugc"),
        CaseTemplate(
            id: "case-perfume", name: "香水氛围广告",
            category: "广告", desc: "雨夜街灯与一滴香水的慢镜头",
            idea: "做一条20秒竖屏香水氛围广告：雨夜街道，女主撑伞走过霓虹街灯，香水瓶在橱窗里被光扫过；中间镜头是香水雾气与雨滴的慢动作交织、她回眸的特写；结尾瓶身英雄镜头配一句广告语。画面湿润通透，带钢琴单音与雨声。",
            style: "竖屏9:16 · 氛围慢镜", workflowID: "wf-firstframe-video"),
        CaseTemplate(
            id: "case-island", name: "海岛旅行Vlog",
            category: "Vlog", desc: "海岛三天两夜：出发、浮潜、夜市、日出",
            idea: "做一支海岛旅行Vlog：机场出发、落地海景、浮潜看珊瑚、夜市吃海鲜、清晨看日出。共6个镜头，第一人称和航拍交替，阳光通透，带海浪声和轻快音乐，每镜头标注一句字幕文案。",
            style: "竖屏9:16 · 阳光通透", workflowID: "wf-storyboard-batch"),
        CaseTemplate(
            id: "case-night-run", name: "城市夜跑口播",
            category: "Vlog", desc: "夜跑者边跑边聊坚持的意义，口播加城市夜景",
            idea: "做一支城市夜跑竖屏Vlog：主角边夜跑边对镜头口播，聊自己坚持跑步三年的变化；镜头在自拍口播、城市夜景空镜、脚步特写之间切换，共6个镜头。台词口语真诚，带呼吸声、脚步声和轻电子乐，结尾在江边停下看对岸灯火。",
            style: "竖屏9:16 · 真人口播", workflowID: "wf-talking-head"),
        CaseTemplate(
            id: "case-neon-dance", name: "霓虹天台独舞MV",
            category: "MV", desc: "雨夜天台、环绕镜头与慢动作雨滴",
            idea: "做一支MV概念片：霓虹雨夜的城市天台，舞者独舞，镜头环绕、慢动作雨滴、霓虹灯倒影。共5个镜头，赛博朋克色调，强节奏剪辑点，结尾定格在城市灯火前。",
            style: "竖屏9:16 · 霓虹赛博", workflowID: "wf-firstframe-video"),
        CaseTemplate(
            id: "case-campus-band", name: "校园乐队MV",
            category: "MV", desc: "毕业前最后一场天台演出，青春群像",
            idea: "做一支校园乐队MV：毕业前一周，四人乐队在教学楼天台排练最后一首歌；镜头从吉他特写、鼓手汗珠、主唱望向操场，到夕阳下全员合唱，共6个镜头。画面清新逆光，带现场乐队声与蝉鸣，结尾四人把拨片抛向天空定格。",
            style: "横屏16:9 · 青春逆光", workflowID: "wf-storyboard-batch"),
        CaseTemplate(
            id: "case-cat-day", name: "橘猫的一天",
            category: "治愈", desc: "叫醒主人、晒太阳、门口等回家",
            idea: "做一部萌宠治愈竖屏短片：一只橘猫清晨叫醒主人、陪主人吃早餐、在窗边晒太阳、傍晚在门口等主人回家。共5个镜头，温暖柔光，慢节奏，带轻音乐和猫叫声，结尾一人一猫依偎看夕阳。",
            style: "竖屏9:16 · 温暖柔光", workflowID: "wf-storyboard-batch"),
        CaseTemplate(
            id: "case-bookstore", name: "雨天书店",
            category: "治愈", desc: "老书店、热茶与一位躲雨的陌生人",
            idea: "做一部治愈系竖屏短片：雨天的老书店，店主给躲雨的陌生人递上一杯热茶，两人在书架间有一搭没一搭地聊起各自最喜欢的一本书。共5个镜头，暖黄灯光、雨声、翻书声，结尾陌生人留下一张写着书名的便签离开，店主笑着贴在墙上。",
            style: "竖屏9:16 · 暖黄灯光", workflowID: "wf-subject-consistency"),
        CaseTemplate(
            id: "case-store", name: "便利店多出的客人",
            category: "悬疑", desc: "监控里出现一个不存在的人，每镜一个线索",
            idea: "做一部悬疑反转竖屏短剧：深夜便利店，店员发现监控里多出一个不存在的客人。共6个镜头，每镜头埋一个线索（时间对不上、影子方向不对、收银小票多打一份），最后一镜反转揭示真相。冷色调，紧张感拉满，带心跳和环境声。",
            style: "竖屏9:16 · 冷色悬疑", workflowID: "wf-drama-precheck"),
        CaseTemplate(
            id: "case-last-train", name: "最后一班地铁",
            category: "悬疑", desc: "末班车上每个乘客都说着同一句话",
            idea: "做一部悬疑竖屏短剧：深夜最后一班地铁，女主发现车厢里每个乘客都在低声重复同一句话，报站声也越来越不对劲。共6个镜头，线索逐个收紧，最后一镜她冲下车回头看，车厢里空无一人。冷白灯光、轨道噪音、压迫感拉满。",
            style: "竖屏9:16 · 冷白压迫", workflowID: "wf-viral-clone"),
    ]
}

// MARK: - Skill store (pure merge / parse / resolve / run planning)

enum SkillStore {
    // MARK: Merge + enable

    /// Builtin + custom (a custom skill with a builtin's id replaces
    /// it — 私人副本）, with the enabled flag applied from the
    /// persisted enabled-id set.
    static func merged(builtin: [SkillDef], custom: [SkillDef],
                       enabledIDs: Set<String>) -> [SkillDef] {
        let customIDs = Set(custom.map { $0.id })
        var out = builtin.filter { !customIDs.contains($0.id) } + custom
        for i in out.indices { out[i].enabled = enabledIDs.contains(out[i].id) }
        return out
    }

    static func toggling(id: String, in enabledIDs: Set<String>,
                         enabled: Bool) -> Set<String> {
        var out = enabledIDs
        if enabled { out.insert(id) } else { out.remove(id) }
        return out
    }

    /// Resolve a model/user-supplied skill reference: exact id, exact
    /// name, then unique name substring.
    static func find(_ ref: String, in skills: [SkillDef]) -> SkillDef? {
        let r = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hit = skills.first(where: { $0.id == r }) { return hit }
        // A custom skill with a builtin's name is the user's private
        // copy / imported update: it wins over the builtin.
        if let hit = skills.first(where: { $0.name == r && !$0.builtin }) {
            return hit
        }
        if let hit = skills.first(where: { $0.name == r }) { return hit }
        let hits = skills.filter { $0.name.contains(r) || $0.id.contains(r) }
        return hits.count == 1 ? hits[0] : nil
    }

    /// "爆款复刻" → "爆款复刻 2" when the canvas already has that
    /// title, so group/node references stay unambiguous.
    static func uniqueTitle(_ title: String,
                            existing: [String]) -> String {
        let taken = Set(existing.map { $0.lowercased() })
        guard taken.contains(title.lowercased()) else { return title }
        var n = 2
        while taken.contains("\(title) \(n)".lowercased()) { n += 1 }
        return "\(title) \(n)"
    }

    /// True when connections among the given nodes form a cycle
    /// (workflow waves then run the cycle as one parallel batch).
    static func hasCycle(nodes: [CanvasNode],
                         connections: [Connection]) -> Bool {
        let ids = Set(nodes.map { $0.id })
        var downstream: [UUID: [UUID]] = [:]
        var indegree: [UUID: Int] = [:]
        for conn in connections
        where ids.contains(conn.from) && ids.contains(conn.to) {
            downstream[conn.from, default: []].append(conn.to)
            indegree[conn.to, default: 0] += 1
        }
        var queue = nodes.map { $0.id }
            .filter { (indegree[$0] ?? 0) == 0 }
        var placed = 0
        while let cur = queue.popLast() {
            placed += 1
            for next in downstream[cur] ?? [] {
                indegree[next, default: 0] -= 1
                if indegree[next] == 0 { queue.append(next) }
            }
        }
        return placed < nodes.count
    }

    static func findWorkflow(_ ref: String,
                             in workflows: [WorkflowTemplate])
        -> WorkflowTemplate? {
        let r = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hit = workflows.first(where: { $0.id == r }) { return hit }
        if let hit = workflows.first(where: {
            $0.name == r && !$0.builtin }) { return hit }
        if let hit = workflows.first(where: { $0.name == r }) { return hit }
        let hits = workflows.filter { $0.name.contains(r) || $0.id.contains(r) }
        return hits.count == 1 ? hits[0] : nil
    }

    // MARK: SKILL.md import / export

    static func slug(_ name: String) -> String {
        var out = ""
        for ch in name.lowercased() {
            if ch == " " || ch == "_" || ch == "-" {
                if !out.isEmpty && !out.hasSuffix("-") { out.append("-") }
            } else if ch.unicodeScalars.allSatisfy({
                CharacterSet.alphanumerics.contains($0)
            }) {
                out.append(ch)
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out
    }

    /// Parse a SKILL.md document: YAML-ish frontmatter
    /// (name/description/category/tags) + markdown body as the
    /// system prompt. Without frontmatter, the first `# heading`
    /// is the name and the rest is the prompt. Returns nil when
    /// there is no usable prompt text.
    static func parseSkillMD(_ text: String) -> SkillDef? {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var name = ""
        var desc = ""
        var category = SkillCatalog.customCategory
        var tags: [String] = []
        var body = normalized.trimmingCharacters(in: .whitespacesAndNewlines)

        let lines = normalized.components(separatedBy: "\n")
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---" {
            var endIndex: Int? = nil
            for i in 1..<lines.count
            where lines[i].trimmingCharacters(in: .whitespaces) == "---" {
                endIndex = i
                break
            }
            if let endIndex {
                for line in lines[1..<endIndex] {
                    guard let colon = line.firstIndex(of: ":") else { continue }
                    let key = line[..<colon]
                        .trimmingCharacters(in: .whitespaces).lowercased()
                    var value = line[line.index(after: colon)...]
                        .trimmingCharacters(in: .whitespaces)
                    if (value.hasPrefix("\"") && value.hasSuffix("\"")
                        || value.hasPrefix("'") && value.hasSuffix("'"))
                        && value.count >= 2 {
                        value = String(value.dropFirst().dropLast())
                    }
                    switch key {
                    case "name": name = value
                    case "description", "desc": desc = value
                    case "category": if !value.isEmpty { category = value }
                    case "tags":
                        tags = value
                            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                            .components(separatedBy: ",")
                            .map { $0.trimmingCharacters(in: .whitespaces) }
                            .filter { !$0.isEmpty }
                    default: break
                    }
                }
                body = lines[(endIndex + 1)...].joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if name.isEmpty {
            // First markdown heading becomes the name.
            let bodyLines = body.components(separatedBy: "\n")
            if let hi = bodyLines.firstIndex(where: {
                $0.hasPrefix("# ")
            }) {
                name = bodyLines[hi].dropFirst(2)
                    .trimmingCharacters(in: .whitespaces)
                var rest = bodyLines
                rest.remove(at: hi)
                body = rest.joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if body.isEmpty { body = desc }
        guard !body.isEmpty else { return nil }
        if name.isEmpty { name = "导入的技能" }
        if desc.isEmpty {
            desc = body.components(separatedBy: "\n")
                .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty
                                && !$0.hasPrefix("#") })?
                .trimmingCharacters(in: .whitespaces) ?? ""
            desc = String(desc.prefix(80))
        }
        // Desktop SKILL.md rules: name ≤80 chars, description
        // truncated at 1024 (docs/plugins/skills.mdx).
        name = String(name.prefix(80))
        desc = String(desc.prefix(1024))
        let id = slug(name).isEmpty ? "custom-skill" : slug(name)
        return SkillDef(id: id, name: name, category: category, desc: desc,
                        systemPrompt: body, tags: tags, builtin: false)
    }

    /// Export as SKILL.md (frontmatter + body). Round-trips through
    /// parseSkillMD for name/description/category/tags/prompt.
    static func exportSkillMD(_ skill: SkillDef) -> String {
        func oneLine(_ s: String) -> String {
            s.replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespaces)
        }
        var out = "---\nname: \(oneLine(skill.name))\n"
        out += "description: \(oneLine(skill.desc))\n"
        out += "category: \(oneLine(skill.category))\n"
        if !skill.tags.isEmpty {
            out += "tags: \(skill.tags.map(oneLine).joined(separator: ", "))\n"
        }
        out += "---\n\n\(skill.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines))\n"
        return out
    }

    // MARK: Template building / subject linking

    /// Build a reusable template from canvas nodes (group frame
    /// excluded; positions become relative offsets, connections
    /// among members rewired by key).
    static func template(from nodes: [CanvasNode],
                         connections: [Connection],
                         name: String, desc: String = "",
                         category: String = "自定义") -> WorkflowTemplate {
        let members = nodes.filter { $0.kind != .group }
            .sorted { ($0.y, $0.x) < ($1.y, $1.x) }
        let minX = members.map { $0.x }.min() ?? 0
        let minY = members.map { $0.y }.min() ?? 0
        var keyByID: [UUID: String] = [:]
        var templateNodes: [TemplateNode] = []
        for (i, node) in members.enumerated() {
            let key = "n\(i + 1)"
            keyByID[node.id] = key
            templateNodes.append(TemplateNode(
                key: key, kind: node.kind, title: node.title,
                prompt: node.kind == .storyboard && !node.scriptText.isEmpty
                    ? node.scriptText : node.prompt,
                dx: node.x - minX, dy: node.y - minY,
                duration: node.duration, aspectRatio: node.aspectRatio,
                directorJSON: node.directorJSON))
        }
        let conns: [TemplateConn] = connections.compactMap { conn in
            guard let f = keyByID[conn.from], let t = keyByID[conn.to]
            else { return nil }
            return TemplateConn(from: f, to: t)
        }
        let slugID = slug(name)
        return WorkflowTemplate(
            id: "custom-\(slugID.isEmpty ? UUID().uuidString.prefix(8).lowercased() : slugID)",
            name: name, desc: desc, category: category,
            nodes: templateNodes, connections: conns, builtin: false)
    }

    /// Subject template nodes need a real SubjectCard behind them:
    /// reuse an existing card with the same name, otherwise create
    /// one from the node title/prompt. Returns cards to append.
    static func linkSubjects(nodes: inout [CanvasNode],
                             existing: [SubjectCard]) -> [SubjectCard] {
        var created: [SubjectCard] = []
        for i in nodes.indices
        where nodes[i].kind == .subject && nodes[i].subjectID == nil {
            let name = nodes[i].title
            if let card = (existing + created).first(where: { $0.name == name }) {
                nodes[i].subjectID = card.id
            } else {
                let card = SubjectCard(name: name, kind: "角色",
                                       desc: nodes[i].prompt)
                created.append(card)
                nodes[i].subjectID = card.id
            }
        }
        return created
    }

    // MARK: Group-as-workflow run planning （拓扑分批）

    /// Generation waves for a workflow run: generatable idle nodes
    /// leveled by their connections among the given nodes. No
    /// connections → one parallel wave. A node whose upstream
    /// (transitively, stopping at done nodes) failed is skipped;
    /// one waiting on a queued/running upstream is held out of
    /// this plan until that upstream settles. Non-generatable
    /// upstream （文字/分镜/主体） counts as satisfied.
    static func waves(nodes: [CanvasNode], connections: [Connection],
                      statuses: [UUID: GenStatus]) -> [[UUID]] {
        analyze(nodes: nodes, connections: connections,
                statuses: statuses).waves
    }

    /// Idle generatable nodes that will be skipped because an
    /// upstream node failed.
    static func skippedDownstream(nodes: [CanvasNode],
                                  connections: [Connection],
                                  statuses: [UUID: GenStatus]) -> Set<UUID> {
        analyze(nodes: nodes, connections: connections,
                statuses: statuses).skipped
    }

    /// True when some idle generatable node is only waiting on a
    /// queued/running upstream (the run loop should poll, not end).
    static func waitingOnRunning(nodes: [CanvasNode],
                                 connections: [Connection],
                                 statuses: [UUID: GenStatus]) -> Bool {
        analyze(nodes: nodes, connections: connections,
                statuses: statuses).waiting
    }

    private struct WaveAnalysis {
        var waves: [[UUID]] = []
        var skipped: Set<UUID> = []
        var waiting: Bool = false
    }

    private static func analyze(nodes: [CanvasNode],
                                connections: [Connection],
                                statuses: [UUID: GenStatus]) -> WaveAnalysis {
        let byID: [UUID: CanvasNode] = Dictionary(
            nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func status(of id: UUID) -> GenStatus {
            statuses[id] ?? byID[id]?.status ?? .idle
        }
        var upstream: [UUID: [UUID]] = [:]
        for conn in connections
        where byID[conn.from] != nil && byID[conn.to] != nil {
            upstream[conn.to, default: []].append(conn.from)
        }
        // Classify each candidate by walking its upstream chain.
        // Done nodes are a satisfied barrier (don't look beyond);
        // failed blocks, queued/running waits, anything else
        // (idle text/storyboard/subject, idle generatable) passes
        // through to its own upstream.
        enum Blocker { case none, failed, running }
        func blocker(of id: UUID) -> Blocker {
            var result: Blocker = .none
            var visited: Set<UUID> = [id]
            var stack = upstream[id] ?? []
            while let cur = stack.popLast() {
                if visited.contains(cur) { continue }
                visited.insert(cur)
                switch status(of: cur) {
                case .done:
                    continue
                case .failed:
                    return .failed
                case .queued, .running:
                    result = .running
                    stack.append(contentsOf: upstream[cur] ?? [])
                case .idle:
                    stack.append(contentsOf: upstream[cur] ?? [])
                }
            }
            return result
        }
        var analysis = WaveAnalysis()
        var runnable: [UUID] = []
        for node in nodes
        where node.kind.isGeneratable && status(of: node.id) == .idle {
            switch blocker(of: node.id) {
            case .failed: analysis.skipped.insert(node.id)
            case .running: analysis.waiting = true
            case .none: runnable.append(node.id)
            }
        }
        // Kahn leveling among runnable candidates; a cycle's
        // remainder runs as one final wave rather than deadlocking.
        let runnableSet = Set(runnable)
        var placed: Set<UUID> = []
        var remaining = runnable
        while !remaining.isEmpty {
            let wave = remaining.filter { id in
                (upstream[id] ?? []).allSatisfy {
                    !runnableSet.contains($0) || placed.contains($0)
                }
            }
            if wave.isEmpty {
                analysis.waves.append(remaining)
                break
            }
            analysis.waves.append(wave)
            placed.formUnion(wave)
            remaining.removeAll { wave.contains($0) }
        }
        return analysis
    }
}
