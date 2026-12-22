import SwiftUI

struct PresetPrompt: Identifiable {
    var id: String { title }
    var title: String
    var subtitle: String
    var icon: String
    var prompt: String
}

enum AssistantPresets {
    static let styles = ["竖屏9:16", "电影感", "动漫风", "写实摄影", "霓虹赛博"]
    static let all: [PresetPrompt] = [
        PresetPrompt(title: "末日生存短剧", subtitle: "《最后一瓶水》· 钩子开场",
            icon: "drop.fill",
            prompt: "做一部末日生存题材竖屏短剧《最后一瓶水》：开场3秒强钩子——少年在废墟里找到最后一瓶水，身后传来陌生人的脚步声。共6个镜头，讲清他从独占、犹豫到把水分给陌生人小女孩的转变，结尾留一个反转：小女孩从包里拿出另一瓶水。画面写实电影感，带环境声和少量对白。"),
        PresetPrompt(title: "都市逆袭短剧", subtitle: "被看不起的人当场翻盘",
            icon: "building.2.fill",
            prompt: "做一部都市逆袭竖屏短剧：开场女主在公司年会被当众羞辱、被迫离职，3秒内亮出冲突；随后她亮出隐藏身份——新任大股东，逐个打脸。共6个镜头，节奏快、对白犀利、每镜头一个爽点，结尾她走进董事长办公室，留悬念。"),
        PresetPrompt(title: "古风仙侠短剧", subtitle: "师徒重逢 · 前世今生",
            icon: "moon.stars.fill",
            prompt: "做一部古风仙侠竖屏短剧：白衣剑仙在桃花林中遇见与亡故师父容貌相同的少女，开场即认错人引发冲突；6个镜头推进试探、救人、发现她颈间与师父相同的玉佩，结尾她开口说出只有师父知道的称呼。画面唯美，云雾、落花、剑光，带古琴氛围声。"),
        PresetPrompt(title: "悬疑反转短剧", subtitle: "每镜一个线索",
            icon: "magnifyingglass",
            prompt: "做一部悬疑反转竖屏短剧：深夜便利店，店员发现监控里多出一个不存在的客人。共6个镜头，每镜头埋一个线索（时间对不上、影子方向不对、收银小票多打一份），最后一镜反转揭示真相。冷色调，紧张感拉满，带心跳和环境声。"),
        PresetPrompt(title: "萌宠治愈短片", subtitle: "小猫的一天",
            icon: "pawprint.fill",
            prompt: "做一部萌宠治愈竖屏短片：一只橘猫清晨叫醒主人、陪主人吃早餐、在窗边晒太阳、傍晚在门口等主人回家。共5个镜头，温暖柔光，慢节奏，带轻音乐和猫叫声，结尾一人一猫依偎看夕阳。"),
        PresetPrompt(title: "产品广告片", subtitle: "15秒卖点轰炸",
            icon: "megaphone.fill",
            prompt: "做一条15秒竖屏产品广告片，产品是一款降噪耳机：开场嘈杂地铁里主角戴上耳机，世界瞬间安静；中间3个镜头快速展示降噪、续航、佩戴舒适三个卖点；结尾产品特写加一句广告语。画面高级、节奏明快，带电子音乐。"),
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
    @State private var messages: [ChatMessage] = [
        ChatMessage(role: "assistant",
                    text: "我是创作助手。选一个预设，或者一句话告诉我想拍什么——我会新建一个项目、拆好分镜、把节点建进画布。")
    ]
    @State private var input = ""
    @State private var storyboardMode = true
    @State private var busy = false
    @State private var selectedStyles: Set<String> = ["竖屏9:16"]
    @State private var showNewProject = false
    @State private var newProjectName = ""
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(messages) { msg in bubble(msg) }
                        if messages.count <= 1 && !busy {
                            presetSection
                        }
                        if busy {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text(storyboardMode ? "正在建项目、拆分镜…" : "正在思考…")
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
                    withAnimation { proxy.scrollTo(messages.last?.id, anchor: .bottom) }
                }
                .onChange(of: busy) { _ in
                    if busy { withAnimation { proxy.scrollTo("typing", anchor: .bottom) } }
                }
            }
            Divider()
            VStack(spacing: 10) {
                Picker("模式", selection: $storyboardMode) {
                    Text("生成短剧项目").tag(true)
                    Text("聊聊").tag(false)
                }
                .pickerStyle(.segmented)
                if storyboardMode {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.badge.plus").font(.caption)
                        Text("发送后会新建一个项目并把分镜建进它的画布")
                            .font(.caption).lineLimit(1)
                        Spacer()
                    }
                    .foregroundColor(Theme.muted)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(AssistantPresets.styles, id: \.self) { style in
                                styleChip(style)
                            }
                        }
                    }
                }
                HStack(alignment: .bottom, spacing: 10) {
                    TextField(storyboardMode ? "一句话创意，比如：末日少年分水给陌生人" : "和助手聊聊…",
                              text: $input, axis: .vertical)
                        .lineLimit(1...4)
                        .padding(12)
                        .background(Theme.card)
                        .cornerRadius(14)
                        .focused($inputFocused)
                    Button(action: { send(input) }) {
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
                    newProjectName = ""
                    showNewProject = true
                } label: {
                    Label("新建项目", systemImage: "folder.badge.plus")
                }
                Button {
                    messages = [ChatMessage(role: "assistant", text: "新对话开始。想拍点什么？")]
                } label: { Image(systemName: "square.and.pencil") }
            }
        }
        .alert("新建项目", isPresented: $showNewProject) {
            TextField("项目名（可留空）", text: $newProjectName)
            Button("取消", role: .cancel) {}
            Button("创建并打开画布") {
                let project = store.addProject(name: newProjectName)
                messages.append(ChatMessage(
                    role: "assistant",
                    text: "项目「\(project.name)」建好了，画布是空的——点下面打开，或者直接告诉我创意，我来拆分镜建节点。",
                    isStoryboardResult: true, projectID: project.id))
                openProject(project.id)
            }
        }
    }

    private var presetSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("预设提示词，点一个直接生成")
                .font(.subheadline).fontWeight(.semibold).foregroundColor(Theme.muted)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10),
                                GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(AssistantPresets.all) { preset in
                    Button {
                        storyboardMode = true
                        send(preset.prompt)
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
        !busy && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func bubble(_ msg: ChatMessage) -> some View {
        HStack {
            if msg.role == "user" { Spacer(minLength: 44) }
            VStack(alignment: .leading, spacing: 8) {
                Text(msg.text)
                    .font(.body)
                    .foregroundColor(msg.role == "user" ? .white : .white.opacity(0.92))
                    .textSelection(.enabled)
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

    private func send(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        input = ""; busy = true
        inputFocused = false
        messages.append(ChatMessage(role: "user", text: text))
        if storyboardMode {
            let styles = AssistantPresets.styles.filter { selectedStyles.contains($0) }
            let idea = styles.isEmpty ? text
                : text + "\n风格要求：" + styles.joined(separator: "、")
            Task {
                do {
                    let result = try await store.buildStoryboard(idea: idea)
                    messages.append(ChatMessage(
                        role: "assistant",
                        text: "项目「\(result.title)」建好了：\(result.sceneCount) 个镜头，每个镜头一张首帧图连一个视频节点，竖排在画布里。打开画布点节点就能逐个生成。",
                        isStoryboardResult: true, projectID: result.projectID))
                } catch {
                    messages.append(ChatMessage(role: "assistant",
                        text: "没建成：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"))
                }
                busy = false
            }
        } else {
            let history: [[String: String]] = messages
                .filter { $0.role == "user" || $0.role == "assistant" }
                .suffix(12)
                .map { ["role": $0.role, "content": $0.text] }
            let replyID = UUID()
            Task {
                var started = false
                do {
                    _ = try await store.api.chatStream(model: store.textModel, messages: history) { piece in
                        Task { @MainActor in
                            if !started {
                                started = true; busy = false
                                messages.append(ChatMessage(id: replyID, role: "assistant", text: piece))
                            } else if let i = messages.firstIndex(where: { $0.id == replyID }) {
                                messages[i].text += piece
                            }
                        }
                    }
                } catch {
                    messages.append(ChatMessage(role: "assistant",
                        text: "出错了：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"))
                }
                busy = false
            }
        }
    }
}
