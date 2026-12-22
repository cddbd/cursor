import SwiftUI

struct AssistantView: View {
    @EnvironmentObject var store: AppStore
    var openCanvas: () -> Void
    @State private var messages: [ChatMessage] = [
        ChatMessage(role: "assistant",
                    text: "我是创作助手。普通聊天直接发；想做短剧就打开下面的「生成分镜到画布」，一句话我帮你拆镜头、建节点。")
    ]
    @State private var input = ""
    @State private var storyboardMode = true
    @State private var busy = false
    @FocusState private var inputFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(messages) { msg in bubble(msg) }
                            if busy {
                                HStack(spacing: 8) {
                                    ProgressView()
                                    Text(storyboardMode ? "正在拆分镜…" : "正在思考…")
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
                    HStack(spacing: 6) {
                        Image(systemName: "folder").font(.caption)
                        Text("当前项目：\(store.currentProject?.name ?? "无")")
                            .font(.caption).lineLimit(1)
                        Spacer()
                        Text("分镜会建到这个项目").font(.caption2)
                    }
                    .foregroundColor(Theme.muted)
                    Toggle(isOn: $storyboardMode) {
                        Label("生成分镜到画布", systemImage: "rectangle.stack.badge.plus")
                            .font(.subheadline).fontWeight(.medium)
                    }
                    .tint(Theme.accent)
                    HStack(alignment: .bottom, spacing: 10) {
                        TextField(storyboardMode ? "一句话创意，比如：末日少年分水给陌生人" : "和助手聊聊…",
                                  text: $input, axis: .vertical)
                            .lineLimit(1...4)
                            .padding(12)
                            .background(Theme.card)
                            .cornerRadius(14)
                            .focused($inputFocused)
                        Button(action: send) {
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
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        messages = [ChatMessage(role: "assistant", text: "新对话开始。想拍点什么？")]
                    } label: { Image(systemName: "square.and.pencil") }
                }
            }
        }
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
                if msg.isStoryboardResult {
                    Button { openCanvas() } label: {
                        Label("去画布看分镜", systemImage: "square.grid.3x3")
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

    private func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        input = ""; busy = true
        messages.append(ChatMessage(role: "user", text: text))
        if storyboardMode {
            Task {
                do {
                    let count = try await store.buildStoryboard(idea: text)
                    messages.append(ChatMessage(
                        role: "assistant",
                        text: "分镜建好了：\(count) 个镜头，每个镜头一张首帧图连一个视频节点，排在当前项目画布下方。点节点就能逐个生成。",
                        isStoryboardResult: true))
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
