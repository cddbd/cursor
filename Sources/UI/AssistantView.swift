import SwiftUI
import PhotosUI

struct PresetPrompt: Identifiable {
    var id: String { title }
    var title: String
    var subtitle: String
    var icon: String
    var prompt: String
}

enum AssistantPresets {
    // 画幅 is its own picker (2.0.2), no longer a style chip.
    static let styles = ["电影感", "动漫风", "写实摄影", "霓虹赛博"]
    static let all: [PresetPrompt] = [
        PresetPrompt(title: "末日生存短剧", subtitle: "《最后一瓶水》· 钩子开场",
            icon: "drop.fill",
            prompt: "做一部末日生存题材短剧《最后一瓶水》：开场3秒强钩子——少年在废墟里找到最后一瓶水，身后传来陌生人的脚步声。共6个镜头，讲清他从独占、犹豫到把水分给陌生人小女孩的转变，结尾留一个反转：小女孩从包里拿出另一瓶水。画面写实电影感，带环境声和少量对白。"),
        PresetPrompt(title: "都市逆袭短剧", subtitle: "被看不起的人当场翻盘",
            icon: "building.2.fill",
            prompt: "做一部都市逆袭短剧：开场女主在公司年会被当众羞辱、被迫离职，3秒内亮出冲突；随后她亮出隐藏身份——新任大股东，逐个打脸。共6个镜头，节奏快、对白犀利、每镜头一个爽点，结尾她走进董事长办公室，留悬念。"),
        PresetPrompt(title: "古风仙侠短剧", subtitle: "师徒重逢 · 前世今生",
            icon: "moon.stars.fill",
            prompt: "做一部古风仙侠短剧：白衣剑仙在桃花林中遇见与亡故师父容貌相同的少女，开场即认错人引发冲突；6个镜头推进试探、救人、发现她颈间与师父相同的玉佩，结尾她开口说出只有师父知道的称呼。画面唯美，云雾、落花、剑光，带古琴氛围声。"),
        PresetPrompt(title: "悬疑反转短剧", subtitle: "每镜一个线索",
            icon: "magnifyingglass",
            prompt: "做一部悬疑反转短剧：深夜便利店，店员发现监控里多出一个不存在的客人。共6个镜头，每镜头埋一个线索（时间对不上、影子方向不对、收银小票多打一份），最后一镜反转揭示真相。冷色调，紧张感拉满，带心跳和环境声。"),
        PresetPrompt(title: "萌宠治愈短片", subtitle: "小猫的一天",
            icon: "pawprint.fill",
            prompt: "做一部萌宠治愈短片：一只橘猫清晨叫醒主人、陪主人吃早餐、在窗边晒太阳、傍晚在门口等主人回家。共5个镜头，温暖柔光，慢节奏，带轻音乐和猫叫声，结尾一人一猫依偎看夕阳。"),
        PresetPrompt(title: "产品广告片", subtitle: "15秒卖点轰炸",
            icon: "megaphone.fill",
            prompt: "做一条15秒产品广告片，产品是一款降噪耳机：开场嘈杂地铁里主角戴上耳机，世界瞬间安静；中间3个镜头快速展示降噪、续航、佩戴舒适三个卖点；结尾产品特写加一句广告语。画面高级、节奏明快，带电子音乐。"),
        PresetPrompt(title: "旅行 Vlog 分镜", subtitle: "海岛三天两夜",
            icon: "airplane",
            prompt: "做一支海岛旅行Vlog分镜：机场出发、落地海景、浮潜看珊瑚、夜市吃海鲜、清晨看日出。共6个镜头，第一人称和航拍交替，阳光通透，带海浪声和轻快音乐，每镜头标注一句字幕文案。"),
        PresetPrompt(title: "MV 概念片", subtitle: "霓虹城市 · 独舞",
            icon: "music.note",
            prompt: "做一支MV概念片：霓虹雨夜的城市天台，舞者独舞，镜头环绕、慢动作雨滴、霓虹灯倒影。共5个镜头，赛博朋克色调，强节奏剪辑点，结尾定格在城市灯火前。"),
    ]
}

struct AssistantView: View {
    @EnvironmentObject var store: AppStore
    var openProject: (UUID) -> Void
    private static let greeting = "先聊聊你的想法，我出方案，你点头我再建项目拆分镜。点下面的灵感起点，或者直接说你想拍什么。"
    @State private var messages: [ChatMessage] =
        AssistantView.loadPersistedMessages()
    @State private var attachmentNotice: String? = nil
    @State private var input = ""
    @State private var busy = false          // discussing / streaming a reply
    @State private var building = false      // confirmed: building project
    @State private var confirmedPlanIDs: Set<UUID> =
        AssistantView.loadPersistedConfirmed()
    @State private var selectedStyles: Set<String> = []
    @State private var attachments = AttachmentState()
    /// All reference images sent in this conversation (for build).
    @State private var conversationAttachments: [String] =
        AssistantView.loadPersistedAttachments()
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var showNewProject = false
    @State private var newProjectName = ""
    @State private var statusText = "正在想方案…"
    @State private var planMessageID: UUID? = nil
    @State private var pendingConfirmID: UUID? = nil
    @State private var confirmContinuation: CheckedContinuation<Bool, Never>? = nil
    @State private var showSkills = false
    @State private var skillsInitialTab = 0
    @FocusState private var inputFocused: Bool

    /// Active skill prompt appended to every system prompt.
    private var skillSuffix: String {
        store.activeSkillPrompt.map { "\n\n" + $0 } ?? ""
    }

    private var latestPlanID: UUID? {
        guard let i = AssistantFlow.latestPlanIndex(in: messages) else { return nil }
        return messages[i].id
    }
    private var styles: [String] {
        AssistantPresets.styles.filter { selectedStyles.contains($0) }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(messages) { msg in bubble(msg) }
                        if messages.count <= 1 && !busy && !building {
                            presetSection
                        }
                        if busy || building {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text(statusText)
                                    .font(.subheadline).foregroundColor(Theme.muted)
                            }
                            .id("typing")
                        }
                    }
                    .padding(16)
                    .padding(.bottom, 24)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: messages.count) { _ in
                    persistSession()
                    withAnimation { proxy.scrollTo(messages.last?.id, anchor: .bottom) }
                }
                .onChange(of: busy) { _ in
                    if busy { withAnimation { proxy.scrollTo("typing", anchor: .bottom) } }
                }
                .onChange(of: building) { _ in
                    if building { withAnimation { proxy.scrollTo("typing", anchor: .bottom) } }
                }
            }
            Divider()
            VStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "bubble.left.and.bubble.right").font(.caption)
                    Text("先聊方案，确认后建项目；也能直接让我改节点、生成")
                        .font(.caption).lineLimit(1)
                    Spacer()
                    Button("跳过讨论直接生成") { directGenerate() }
                        .font(.caption)
                        .foregroundColor(Theme.muted)
                        .disabled(!canSend)
                }
                .foregroundColor(Theme.muted)
                if let skill = store.activeSkill {
                    HStack(spacing: 6) {
                        Button {
                            skillsInitialTab = 0
                            showSkills = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "wand.and.stars")
                                    .font(.caption)
                                Text("技能：\(skill.name)")
                                    .font(.caption).fontWeight(.semibold)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Theme.accent.opacity(0.18))
                            .foregroundColor(Theme.accent)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        Button {
                            store.setActiveSkill(id: nil)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption).foregroundColor(Theme.muted)
                        }
                        .buttonStyle(.plain)
                        Spacer()
                    }
                }
                if let channel = store.activeChannel,
                   channel.protocolKind != "openai" {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle").font(.caption)
                        Text("当前渠道「\(channel.name)」是 \(ModelChannel.protocolLabel(channel.protocolKind)) 协议，只能聊天；助手工具需 OpenAI 兼容渠道（我的 → 渠道切换）")
                            .font(.caption).lineLimit(2)
                        Spacer()
                    }
                    .foregroundColor(Theme.accent)
                }
                ratioRow
                if let attachmentNotice {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.circle")
                            .font(.caption)
                        Text(attachmentNotice).font(.caption)
                        Spacer()
                        Button {
                            self.attachmentNotice = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                        }
                        .buttonStyle(.plain)
                    }
                    .foregroundColor(Theme.accent)
                }
                if attachments.count > 0 { attachmentStrip }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(AssistantPresets.styles, id: \.self) { style in
                            styleChip(style)
                        }
                    }
                }
                HStack(alignment: .bottom, spacing: 10) {
                    Button {
                        showPhotoPicker = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 30))
                            .foregroundColor(attachments.isFull
                                             ? Theme.muted : Theme.accent)
                    }
                    .disabled(attachments.isFull || busy || building)
                    .accessibilityLabel("添加参考图片")
                    TextField("说说你的想法，比如：末日少年分水给陌生人",
                              text: $input, axis: .vertical)
                        .lineLimit(1...4)
                        .padding(12)
                        .background(Theme.card)
                        .cornerRadius(14)
                        .focused($inputFocused)
                    Button(action: { send() }) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 34))
                            .foregroundColor(canSend ? Theme.accent : Theme.muted)
                    }
                    .disabled(!canSend)
                }
            }
            .padding(14)
            .background(Theme.bg)
        }
        .background(Theme.bg)
        .keyboardDoneToolbar()
        .navigationTitle("创作助手")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    skillsInitialTab = 0
                    showSkills = true
                } label: {
                    Label("技能", systemImage: "graduationcap")
                }
                Button {
                    newProjectName = ""
                    showNewProject = true
                } label: {
                    Label("新建项目", systemImage: "folder.badge.plus")
                }
                Button {
                    // Never reset under a running reply/build: the
                    // in-flight turn would land in the new session
                    // and its tools would keep executing.
                    guard !busy, !building else { return }
                    resolveConfirmation(false)
                    messages = [ChatMessage(role: "assistant", text: AssistantView.greeting)]
                    confirmedPlanIDs = []
                    planMessageID = nil
                    input = ""
                    attachments.clear()
                    conversationAttachments = []
                    store.agentReferenceFiles = []
                    persistSession()
                } label: { Image(systemName: "square.and.pencil") }
                .disabled(busy || building)
            }
        }
        .photosPicker(isPresented: $showPhotoPicker,
                      selection: $pickerItems,
                      maxSelectionCount: AttachmentState.maxCount
                          - attachments.count,
                      matching: .images)
        .onChange(of: pickerItems) { items in
            guard !items.isEmpty else { return }
            pickerItems = []
            Task { await addAttachments(items) }
        }
        .sheet(isPresented: $showSkills) {
            NavigationStack {
                SkillsView(initialTab: skillsInitialTab,
                           openProject: openProject,
                           onClose: { showSkills = false })
                    .environmentObject(store)
            }
        }
        .onAppear {
            consumePendingInput()
            if store.agentReferenceFiles.isEmpty {
                store.agentReferenceFiles = conversationAttachments
            }
        }
        .onChange(of: busy) { if !$0 { persistSession() } }
        .onChange(of: building) { if !$0 { persistSession() } }
        .onChange(of: store.pendingAssistantInput) { _ in
            consumePendingInput()
        }
        .alert("新建项目", isPresented: $showNewProject) {
            TextField("项目名（可留空）", text: $newProjectName)
            Button("取消", role: .cancel) {}
            Button("创建并打开画布") {
                let project = store.addProject(name: newProjectName)
                messages.append(ChatMessage(
                    role: "assistant",
                    text: "项目「\(project.name)」建好了，画布是空的——点下面打开，或者先和我聊聊想法，确认方案后我来拆分镜建节点。",
                    isStoryboardResult: true, projectID: project.id))
                openProject(project.id)
            }
        }
    }

    // MARK: Session persistence
    // Desktop keeps persistent assistant sessions; the phone keeps
    // the current conversation (text turns only — tool/plan/confirm
    // cards are transient) across tab switches and relaunches.
    private static let sessionKey = "assistantSessionV1"

    private static func loadPersisted() -> [String: Any] {
        guard let data = UserDefaults.standard.data(forKey: sessionKey),
              let obj = (try? JSONSerialization.jsonObject(with: data))
                  as? [String: Any] else { return [:] }
        return obj
    }
    private static func loadPersistedMessages() -> [ChatMessage] {
        let raw = loadPersisted()["messages"] as? [[String: Any]] ?? []
        let msgs: [ChatMessage] = raw.compactMap { d in
            guard let role = d["role"] as? String,
                  let text = d["text"] as? String,
                  role == "user" || role == "assistant" else { return nil }
            return ChatMessage(
                id: (d["id"] as? String).flatMap(UUID.init(uuidString:))
                    ?? UUID(),
                role: role, text: text,
                isStoryboardResult: d["result"] as? Bool ?? false,
                isPlan: d["plan"] as? Bool ?? false,
                projectID: (d["project"] as? String)
                    .flatMap(UUID.init(uuidString:)),
                attachmentFiles: d["files"] as? [String] ?? [])
        }
        return msgs.isEmpty
            ? [ChatMessage(role: "assistant", text: greeting)] : msgs
    }
    private static func loadPersistedAttachments() -> [String] {
        Array((loadPersisted()["attachments"] as? [String] ?? [])
            .suffix(AttachmentState.maxCount))
    }
    private static func loadPersistedConfirmed() -> Set<UUID> {
        Set((loadPersisted()["confirmed"] as? [String] ?? [])
            .compactMap(UUID.init(uuidString:)))
    }
    private func persistSession() {
        let stored: [[String: Any]] = messages
            .filter { $0.role == "user" || $0.role == "assistant" }
            .suffix(100)
            .map { msg in
                var d: [String: Any] = [
                    "id": msg.id.uuidString, "role": msg.role,
                    "text": msg.text, "plan": msg.isPlan,
                    "result": msg.isStoryboardResult,
                    "files": msg.attachmentFiles]
                if let pid = msg.projectID {
                    d["project"] = pid.uuidString
                }
                return d
            }
        let obj: [String: Any] = [
            "messages": stored,
            "attachments": conversationAttachments,
            "confirmed": confirmedPlanIDs.map { $0.uuidString }]
        if let data = try? JSONSerialization.data(withJSONObject: obj) {
            UserDefaults.standard.set(data, forKey: Self.sessionKey)
        }
    }

    /// 案例「让 Agent 照着做」: adopt the pending idea into the
    /// composer (never auto-send — discuss first).
    private func consumePendingInput() {
        guard let pending = store.pendingAssistantInput,
              !pending.isEmpty else { return }
        store.pendingAssistantInput = nil
        let draft = input.trimmingCharacters(in: .whitespacesAndNewlines)
        input = draft.isEmpty || draft == pending
            ? pending : draft + "\n" + pending
        inputFocused = true
    }

    private var presetSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    skillsInitialTab = 2
                    showSkills = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.rectangle")
                        Text("案例库").fontWeight(.semibold)
                        Text("照着做 / 同款画布").font(.caption)
                            .foregroundColor(Theme.muted)
                    }
                    .font(.subheadline).foregroundColor(Theme.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Theme.card).cornerRadius(14)
                    .overlay(RoundedRectangle(cornerRadius: 14)
                        .stroke(Theme.cardBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
                Button {
                    skillsInitialTab = 0
                    showSkills = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "graduationcap")
                        Text("技能与工作流").fontWeight(.semibold)
                    }
                    .font(.subheadline).foregroundColor(Theme.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Theme.card).cornerRadius(14)
                    .overlay(RoundedRectangle(cornerRadius: 14)
                        .stroke(Theme.cardBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            Text("灵感起点，点一个填进输入框，先聊再建")
                .font(.subheadline).fontWeight(.semibold).foregroundColor(Theme.muted)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10),
                                GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(AssistantPresets.all) { preset in
                    Button {
                        // Fill the composer only — never auto-send or
                        // build, and never clobber a typed draft.
                        let draft = input.trimmingCharacters(
                            in: .whitespacesAndNewlines)
                        input = draft.isEmpty ? preset.prompt
                            : draft + "\n" + preset.prompt
                        inputFocused = true
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Image(systemName: preset.icon)
                                .foregroundColor(Theme.accent).font(.title3)
                            Text(preset.title).font(.subheadline).fontWeight(.semibold)
                                .foregroundColor(.white).lineLimit(1)
                            Text(preset.subtitle).font(.caption)
                                .foregroundColor(Theme.muted).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Theme.card).cornerRadius(14)
                        .overlay(RoundedRectangle(cornerRadius: 14)
                            .stroke(Theme.cardBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.top, 4)
    }

    /// 画幅选择 (2.0.2): single-select, persisted in store, flows
    /// into plan prompt, nodes, batch and timeline default.
    private var ratioRow: some View {
        HStack(spacing: 8) {
            Label("画幅", systemImage: "aspectratio")
                .font(.caption).fontWeight(.semibold)
                .foregroundColor(Theme.muted)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ParamCompat.composerRatios, id: \.value) { item in
                        let active = store.composerAspect == item.value
                        Button {
                            store.composerAspect = item.value
                        } label: {
                            VStack(spacing: 1) {
                                Text(item.value)
                                    .font(.caption).fontWeight(.bold)
                                Text(item.label).font(.caption2)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(active ? Theme.accent : Theme.card)
                            .foregroundColor(active ? .white : Theme.muted)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10)
                                .stroke(active ? Theme.accent
                                        : Theme.cardBorder, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments.files, id: \.self) { file in
                    ZStack(alignment: .topTrailing) {
                        attachmentThumb(file, size: 56)
                        Button {
                            attachments.remove(file)
                            store.agentReferenceFiles =
                                AssistantFlow.cappedConversationAttachments(
                                    existing: conversationAttachments,
                                    adding: attachments.files)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption).foregroundColor(.white)
                                .background(Circle()
                                    .fill(Color.black.opacity(0.55)))
                        }
                        .buttonStyle(.plain)
                        .padding(2)
                    }
                }
                Text("\(attachments.count)/\(AttachmentState.maxCount) 张参考图")
                    .font(.caption).foregroundColor(Theme.muted)
            }
        }
    }

    @ViewBuilder
    private func attachmentThumb(_ file: String, size: CGFloat) -> some View {
        if let data = store.attachmentData(file),
           let image = UIImage(data: data) {
            Image(uiImage: image).resizable().scaledToFill()
                .frame(width: size, height: size).clipped()
                .cornerRadius(10)
        } else {
            Rectangle().fill(Theme.card)
                .frame(width: size, height: size).cornerRadius(10)
                .overlay(Image(systemName: "photo")
                    .foregroundColor(Theme.muted))
        }
    }

    /// Load picked photos, downscale to <=1280 long edge JPEG, save
    /// into refs, append to composer attachments (cap 8).
    private func addAttachments(_ items: [PhotosPickerItem]) async {
        var failed = 0
        var overflow = 0
        for item in items {
            if attachments.isFull { overflow += 1; continue }
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data) else {
                failed += 1; continue
            }
            let maxEdge: CGFloat = 1280
            let scale = min(1, maxEdge / max(image.size.width,
                                             image.size.height))
            let target = CGSize(width: image.size.width * scale,
                                height: image.size.height * scale)
            let resized = UIGraphicsImageRenderer(size: target).image { _ in
                image.draw(in: CGRect(origin: .zero, size: target))
            }
            guard let jpeg = resized.jpegData(compressionQuality: 0.85),
                  let file = store.saveAttachment(jpeg) else {
                failed += 1; continue
            }
            if attachments.add([file]) == 0 { overflow += 1 }
        }
        // Union with references already sent in this conversation —
        // picking more photos must not drop the earlier ones.
        store.agentReferenceFiles =
            AssistantFlow.cappedConversationAttachments(
                existing: conversationAttachments,
                adding: attachments.files)
        var notes: [String] = []
        if failed > 0 { notes.append("\(failed) 张图片没读进来") }
        if overflow > 0 {
            notes.append("参考图最多 \(AttachmentState.maxCount) 张，\(overflow) 张没加上")
        }
        attachmentNotice = notes.isEmpty ? nil
            : notes.joined(separator: "；") + "，现在共 \(attachments.count) 张"
    }

    private func styleChip(_ style: String) -> some View {
        let active = selectedStyles.contains(style)
        return Button {
            if active { selectedStyles.remove(style) } else { selectedStyles.insert(style) }
        } label: {
            Text(style).font(.caption).fontWeight(.medium)
                .padding(.horizontal, 11).padding(.vertical, 6)
                .background(active ? Theme.accent : Theme.card)
                .foregroundColor(active ? .white : Theme.muted)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var canSend: Bool {
        !busy && !building &&
            (!input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
             || attachments.count > 0)
    }

    @ViewBuilder
    private func bubble(_ msg: ChatMessage) -> some View {
        if let card = msg.toolCard {
            toolCardView(card)
        } else if let steps = msg.planSteps {
            planView(steps)
        } else if msg.role == "confirm" {
            confirmView(msg)
        } else {
            textBubble(msg)
        }
    }

    private func toolCardView(_ card: ToolCard) -> some View {
        HStack(spacing: 10) {
            Image(systemName: AgentTools.icon(for: card.toolName))
                .foregroundColor(Theme.accent).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(card.label).font(.subheadline).fontWeight(.semibold)
                    .foregroundColor(.white)
                Text(card.summary).font(.caption).foregroundColor(Theme.muted)
            }
            Spacer()
            switch card.status {
            case "running", "awaiting":
                ProgressView().scaleEffect(0.8)
            case "done":
                Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
            default:
                Image(systemName: "xmark.circle.fill").foregroundColor(.red)
            }
        }
        .padding(12)
        .background(Theme.card).cornerRadius(14)
        .overlay(RoundedRectangle(cornerRadius: 14)
            .stroke(Theme.cardBorder, lineWidth: 1))
        .padding(.trailing, 44)
    }

    private func planView(_ steps: [PlanStep]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("制作计划", systemImage: "list.bullet.clipboard")
                .font(.subheadline).fontWeight(.semibold)
                .foregroundColor(Theme.accent)
            ForEach(steps) { step in
                HStack(spacing: 8) {
                    switch step.status {
                    case "done":
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green).font(.caption)
                    case "running":
                        ProgressView().scaleEffect(0.65).frame(width: 14)
                    default:
                        Image(systemName: "circle")
                            .foregroundColor(Theme.muted).font(.caption)
                    }
                    Text(step.title).font(.subheadline)
                        .foregroundColor(step.status == "pending"
                                         ? Theme.muted : .white)
                }
            }
        }
        .padding(12)
        .background(Theme.card).cornerRadius(14)
        .overlay(RoundedRectangle(cornerRadius: 14)
            .stroke(Theme.cardBorder, lineWidth: 1))
        .padding(.trailing, 44)
    }

    private func confirmView(_ msg: ChatMessage) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("需要你确认", systemImage: "exclamationmark.shield")
                .font(.subheadline).fontWeight(.semibold)
                .foregroundColor(Theme.accent)
            Text(msg.text).font(.body).foregroundColor(.white.opacity(0.92))
            if msg.id == pendingConfirmID {
                HStack(spacing: 12) {
                    Button { resolveConfirmation(true) } label: {
                        Label("确认执行", systemImage: "checkmark")
                            .font(.subheadline).fontWeight(.semibold)
                    }
                    .foregroundColor(Theme.accent)
                    Button { resolveConfirmation(false) } label: {
                        Label("取消", systemImage: "xmark")
                            .font(.subheadline)
                    }
                    .foregroundColor(Theme.muted)
                }
            }
        }
        .padding(12)
        .background(Theme.card).cornerRadius(14)
        .overlay(RoundedRectangle(cornerRadius: 14)
            .stroke(Theme.accent.opacity(0.5), lineWidth: 1))
        .padding(.trailing, 44)
    }

    private func textBubble(_ msg: ChatMessage) -> some View {
        HStack {
            if msg.role == "user" { Spacer(minLength: 44) }
            VStack(alignment: .leading, spacing: 8) {
                if !msg.attachmentFiles.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(msg.attachmentFiles, id: \.self) { file in
                                attachmentThumb(file, size: 72)
                            }
                        }
                    }
                }
                Text(msg.text)
                    .font(.body)
                    .foregroundColor(msg.role == "user" ? .white : .white.opacity(0.92))
                    .textSelection(.enabled)
                if msg.isPlan && msg.id == latestPlanID
                    && !confirmedPlanIDs.contains(msg.id) {
                    Divider().background(Theme.cardBorder)
                    Button { confirmPlan(msg) } label: {
                        Label("确认方案，建项目拆分镜（\(ParamCompat.aspectDisplay(store.composerAspect))\(conversationAttachments.count > 0 ? " · \(conversationAttachments.count) 张参考图" : "")）",
                              systemImage: "folder.badge.plus")
                            .font(.subheadline).fontWeight(.semibold)
                    }
                    .foregroundColor(Theme.accent)
                    .disabled(busy || building)
                    Button {
                        input = "换个方向："
                        inputFocused = true
                    } label: {
                        Label("换个方向 / 继续聊", systemImage: "arrow.triangle.2.circlepath")
                            .font(.subheadline)
                    }
                    .foregroundColor(Theme.muted)
                    .disabled(busy || building)
                }
                if msg.isStoryboardResult, let pid = msg.projectID {
                    Button { openProject(pid) } label: {
                        Label("打开项目画布", systemImage: "square.grid.3x3")
                            .font(.subheadline).fontWeight(.semibold)
                    }
                    .foregroundColor(Theme.accent)
                }
            }
            .padding(12)
            .background(msg.role == "user" ? Theme.accent : Theme.card)
            .cornerRadius(16)
            if msg.role != "user" { Spacer(minLength: 44) }
        }
    }

    /// Discussion phase: send the idea, get a plan back. Never builds.
    /// Explicit canvas operations route to the tool loop instead.
    private func send() {
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!raw.isEmpty || attachments.count > 0),
              !busy, !building else { return }
        if raw.isEmpty { raw = "按我附的参考图做一条短片" }
        if AssistantFlow.isToolRequest(raw) {
            runToolChat(raw)
            return
        }
        let sentFiles = attachments.files
        let text = AssistantFlow.outgoingText(
            raw, styles: styles, ratio: store.composerAspect,
            attachmentCount: sentFiles.count)
        input = ""; busy = true
        statusText = "正在想方案…"
        inputFocused = false
        attachments.clear()
        conversationAttachments =
            AssistantFlow.cappedConversationAttachments(
                existing: conversationAttachments, adding: sentFiles)
        store.agentReferenceFiles = conversationAttachments
        messages.append(ChatMessage(role: "user", text: text,
                                    attachmentFiles: sentFiles))
        var history: [[String: Any]] = [
            ["role": "system",
             "content": AssistantFlow.planSystemPrompt + skillSuffix]
        ]
        history += messages
            .filter { $0.role == "user" || $0.role == "assistant" }
            .suffix(12)
            .map { msg -> [String: Any] in
                // Latest user turn carries the actual images (vision);
                // older turns stay text to bound payload size.
                if msg.id == messages.last?.id,
                   !msg.attachmentFiles.isEmpty {
                    let urls = msg.attachmentFiles.compactMap { file in
                        store.attachmentData(file).map {
                            "data:image/jpeg;base64,"
                                + $0.base64EncodedString()
                        }
                    }
                    return ["role": msg.role,
                            "content": AssistantFlow.visionContent(
                                text: msg.text, imageDataURLs: urls)]
                }
                return ["role": msg.role, "content": msg.text]
            }
        let replyID = UUID()
        Task {
            var started = false
            do {
                let full = try await store.api.chatStreamAny(
                    model: store.textModel, messages: history) { piece in
                    Task { @MainActor in
                        if !started {
                            started = true; busy = false
                            messages.append(ChatMessage(id: replyID, role: "assistant", text: piece))
                        } else if let i = messages.firstIndex(where: { $0.id == replyID }) {
                            messages[i].text += piece
                        }
                    }
                }
                // Mark confirmable only once the full plan has arrived.
                if let i = messages.firstIndex(where: { $0.id == replyID }) {
                    if messages[i].text.isEmpty { messages[i].text = full }
                    messages[i].isPlan = AssistantFlow.looksLikePlan(messages[i].text)
                } else if !full.isEmpty {
                    messages.append(ChatMessage(
                        id: replyID, role: "assistant", text: full,
                        isPlan: AssistantFlow.looksLikePlan(full)))
                } else {
                    messages.append(ChatMessage(role: "assistant",
                        text: "模型没返回内容，方案没出成。再发一次试试，或者换个说法。"))
                }
            } catch {
                messages.append(ChatMessage(role: "assistant",
                    text: "出错了：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"))
            }
            busy = false
        }
    }

    // MARK: Agent tool execution

    /// Render one agent event: tool cards update in place by call id,
    /// the plan checklist is a single message updated per plan_update.
    private func handleAgentEvent(_ event: AgentEvent) {
        switch event {
        case .toolStarted(let card), .toolFinished(let card):
            if let i = messages.firstIndex(where: { $0.toolCard?.id == card.id }) {
                messages[i].toolCard = card
            } else {
                messages.append(ChatMessage(role: "tool", text: card.summary,
                                            toolCard: card))
            }
            if card.status == "running" {
                statusText = "正在\(card.label)…"
            }
        case .planUpdated(let steps):
            if let pid = planMessageID,
               let i = messages.firstIndex(where: { $0.id == pid }) {
                messages[i].planSteps = steps
            } else {
                let msg = ChatMessage(role: "plan", text: "制作计划",
                                      planSteps: steps)
                planMessageID = msg.id
                messages.append(msg)
            }
        }
    }

    /// Inline confirm card for gated tools in ad-hoc chat. The agent
    /// loop suspends here until the user taps 确认执行 / 取消.
    private func requestConfirmation(_ calls: [ToolCallRequest]) async -> Bool {
        // List the whole batch: approval executes every call in it,
        // not just the gated ones that triggered the card.
        let lines = calls.map { call -> String in
            let args = (try? AgentTools.parseArguments(call.argumentsJSON)) ?? [:]
            var target = AgentTools.optString(args, "node")
                ?? AgentTools.optString(args, "group")
                ?? AgentTools.optString(args, "workflow")
                ?? AgentTools.optString(args, "title") ?? ""
            if call.name == "batch_generate" {
                target = "全部未生成节点（"
                    + (AgentTools.optString(args, "kind") ?? "all") + "）"
            }
            if call.name == "run_workflow", target.isEmpty {
                if let nodes = args["nodes"] as? [Any], !nodes.isEmpty {
                    target = "\(nodes.count) 个节点"
                } else {
                    target = "当前项目全部可生成节点"
                }
            }
            if call.name == "mcp_call" {
                target = (AgentTools.optString(args, "server") ?? "")
                    + " / " + (AgentTools.optString(args, "tool") ?? "")
            }
            if call.name == "timeline_rough_cut" {
                target = "替换现有时间线"
            }
            let mark = AgentTools.isGated(call.name) ? "⚠ " : ""
            return "· " + mark + AgentTools.label(for: call.name)
                + (target.isEmpty ? "" : "「\(target)」")
        }
        let msg = ChatMessage(
            role: "confirm",
            text: "助手想执行这一批（共 \(calls.count) 步，⚠ 为需确认项）：\n"
                + lines.joined(separator: "\n")
                + "\n生成会消耗额度，删除/粗剪替换不可恢复。取消则整批都不执行。")
        pendingConfirmID = msg.id
        messages.append(msg)
        statusText = "等你确认…"
        return await withCheckedContinuation { continuation in
            confirmContinuation = continuation
        }
    }

    private func resolveConfirmation(_ approved: Bool) {
        pendingConfirmID = nil
        let continuation = confirmContinuation
        confirmContinuation = nil
        continuation?.resume(returning: approved)
    }

    /// Ad-hoc canvas operation via the tool loop (gated tools confirm).
    private func runToolChat(_ raw: String) {
        let sentFiles = attachments.files
        input = ""; busy = true
        statusText = "正在操作画布…"
        inputFocused = false
        planMessageID = nil
        attachments.clear()
        conversationAttachments =
            AssistantFlow.cappedConversationAttachments(
                existing: conversationAttachments, adding: sentFiles)
        store.agentReferenceFiles = conversationAttachments
        messages.append(ChatMessage(
            role: "user",
            text: AssistantFlow.outgoingText(
                raw, styles: styles, ratio: store.composerAspect,
                attachmentCount: sentFiles.count),
            attachmentFiles: sentFiles))
        var history: [[String: Any]] = [
            ["role": "system", "content": AssistantFlow.agentChatSystemPrompt + skillSuffix]
        ]
        history += messages
            .filter { $0.role == "user" || $0.role == "assistant" }
            .suffix(10)
            .map { msg -> [String: Any] in
                // Latest turn carries the actual images (vision),
                // same as the discussion path — the text says
                // 参考图已附，so the model must really see them.
                if msg.id == messages.last?.id,
                   !msg.attachmentFiles.isEmpty {
                    let urls = msg.attachmentFiles.compactMap { file in
                        store.attachmentData(file).map {
                            "data:image/jpeg;base64,"
                                + $0.base64EncodedString()
                        }
                    }
                    if !urls.isEmpty {
                        return ["role": msg.role,
                                "content": AssistantFlow.visionContent(
                                    text: msg.text, imageDataURLs: urls)]
                    }
                }
                return ["role": msg.role, "content": msg.text]
            }
        Task {
            do {
                let outcome = try await store.runAgent(
                    messages: history, authorized: false,
                    onEvent: { event in handleAgentEvent(event) },
                    confirmHandler: { calls in
                        await requestConfirmation(calls)
                    })
                var text = outcome.text
                if outcome.failedCount > 0, !outcome.cancelled {
                    text += "\n（其中 \(outcome.failedCount) 步失败，原因在上面的工具卡里）"
                }
                messages.append(ChatMessage(
                    role: "assistant", text: text,
                    isStoryboardResult: outcome.createdProjectID != nil,
                    projectID: outcome.createdProjectID))
            } catch {
                messages.append(ChatMessage(role: "assistant",
                    text: "出错了：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"))
            }
            busy = false
        }
    }

    /// Build a confirmed plan (or direct-generate idea) through the
    /// tool loop. Falls back to the storyboard-JSON builder only when
    /// the tool run created no project at all, so a partial tool build
    /// is never duplicated.
    private func executePlanWithTools(plan: String, conversation: [String],
                                      planStyles: [String]) async -> Bool {
        let ratio = store.composerAspect
        let referenceFiles = conversationAttachments
        store.agentReferenceFiles = referenceFiles
        planMessageID = nil
        statusText = "正在按方案建项目、拆分镜…"
        let history: [[String: Any]] = [
            ["role": "system",
             "content": AssistantFlow.agentExecuteSystemPrompt + skillSuffix],
            ["role": "user",
             "content": AssistantFlow.executionPrompt(
                plan: plan, conversation: conversation, styles: planStyles,
                ratio: ratio, attachmentCount: referenceFiles.count)],
        ]
        do {
            // Confirming the plan authorizes BUILDING nodes, not
            // spending generation quota: gated tools still get a
            // real confirm card if the model calls them.
            let outcome = try await store.runAgent(
                messages: history, authorized: true,
                onEvent: { event in handleAgentEvent(event) },
                confirmHandler: { calls in
                    await requestConfirmation(calls)
                })
            if let pid = outcome.createdProjectID {
                store.applyComposerContext(
                    projectID: pid, ratio: ratio,
                    referenceFiles: referenceFiles)
            }
            if let pid = outcome.createdProjectID,
               let project = store.project(id: pid), !project.nodes.isEmpty {
                // Factual counts from the store, whatever the model
                // claimed in its summary.
                let facts = "项目「\(project.name)」现在有 \(project.nodes.count) 个节点、\(project.connections.count) 条连线"
                    + (outcome.failedCount > 0
                       ? "，\(outcome.failedCount) 步工具失败（看上面的工具卡）" : "")
                    + "。打开画布点节点就能逐个生成。"
                let summary = outcome.text.isEmpty
                    ? "按方案建好了：" + facts
                    : outcome.text + "\n" + facts
                messages.append(ChatMessage(
                    role: "assistant", text: summary,
                    isStoryboardResult: true, projectID: pid))
                return true
            }
            if let pid = outcome.createdProjectID {
                // Project exists but no nodes: report honestly and
                // mark the plan consumed — re-confirming would
                // create a duplicate project.
                messages.append(ChatMessage(
                    role: "assistant",
                    text: "项目建了但节点没建完（工具执行 \(outcome.executedCount) 步"
                        + (outcome.failedCount > 0
                           ? "，\(outcome.failedCount) 步失败" : "")
                        + "）。打开画布看看，或者直接跟我说「把分镜节点补上」，不要重复确认方案（会再建一个项目）。",
                    isStoryboardResult: true, projectID: pid))
                return true
            }
            // No project at all: model didn't use tools — JSON fallback.
            statusText = "工具没建起来，换分镜拆解补建…"
            let result = try await store.buildStoryboard(
                plan: plan, conversation: conversation, styles: planStyles,
                ratio: ratio, referenceFiles: referenceFiles)
            messages.append(ChatMessage(
                role: "assistant",
                text: "建好了：项目「\(result.title)」，\(result.sceneCount) 个镜头，每个镜头一张首帧图连一个视频节点，竖排在画布里。打开画布点节点就能逐个生成。",
                isStoryboardResult: true, projectID: result.projectID))
            return true
        } catch {
            messages.append(ChatMessage(role: "assistant",
                text: "没建成：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription) 方案还在，确认按钮可以再点一次。"))
            return false
        }
    }

    /// The ONLY discussion-path entry to building: user confirmed the
    /// plan, which also authorizes gated tools for this execution.
    private func confirmPlan(_ msg: ChatMessage) {
        guard !busy, !building, !confirmedPlanIDs.contains(msg.id) else { return }
        building = true
        inputFocused = false
        let conversation = messages
            .filter { $0.id != msg.id && ($0.role == "user" || $0.role == "assistant") }
            .suffix(10)
            .map { ($0.role == "user" ? "用户：" : "助手：") + $0.text }
        let planStyles = styles
        Task {
            let built = await executePlanWithTools(
                plan: msg.text, conversation: conversation,
                planStyles: planStyles)
            if built { confirmedPlanIDs.insert(msg.id) }
            building = false
        }
    }

    /// Explicit opt-in shortcut: skip discussion, build from composer
    /// text through the same tool execution path.
    private func directGenerate() {
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!raw.isEmpty || attachments.count > 0),
              !busy, !building else { return }
        if raw.isEmpty { raw = "按我附的参考图做一条短片" }
        let sentFiles = attachments.files
        let text = AssistantFlow.outgoingText(
            raw, styles: styles, ratio: store.composerAspect,
            attachmentCount: sentFiles.count)
        input = ""; building = true
        inputFocused = false
        attachments.clear()
        conversationAttachments =
            AssistantFlow.cappedConversationAttachments(
                existing: conversationAttachments, adding: sentFiles)
        store.agentReferenceFiles = conversationAttachments
        messages.append(ChatMessage(role: "user", text: text,
                                    attachmentFiles: sentFiles))
        let planStyles = styles
        Task {
            _ = await executePlanWithTools(plan: text, conversation: [],
                                           planStyles: planStyles)
            building = false
        }
    }
}
