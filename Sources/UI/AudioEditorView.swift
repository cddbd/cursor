import SwiftUI
import UniformTypeIdentifiers

/// 音频节点编辑区：台词在父编辑页的提示词区，这里管声音参数、
/// 生成配音（本机语音合成 / 已配置的远程配音模型）、导入音频、
/// 录音、播放。Render as Form sections inside NodeEditorView.
struct AudioEditorSections: View {
    @EnvironmentObject var store: AppStore
    var projectID: UUID
    var nodeID: UUID
    /// Parent's台词 draft is empty (node.prompt is stale until save).
    var promptEmpty: Bool = false
    /// Parent saves the 台词 field first, then generation reads it.
    var onGenerate: () -> Void

    @StateObject private var playback = AudioPlayback()
    @StateObject private var recorder = AudioRecorderBox()
    @State private var showImporter = false
    @State private var errorText: String? = nil

    private var node: CanvasNode? { store.node(projectID: projectID, nodeID: nodeID) }

    var body: some View {
        if let node {
            Section("声音") {
                Picker("声音", selection: binding(\CanvasNode.voice, fallback: "默认")) {
                    ForEach(VoicePreset.voices, id: \.self) { Text($0).tag($0) }
                }
                Picker("情绪", selection: binding(\CanvasNode.emotion, fallback: "自然")) {
                    ForEach(VoicePreset.emotions, id: \.self) { Text($0).tag($0) }
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("语速")
                        Spacer()
                        Text(String(format: "%.1fx", node.speed))
                            .foregroundColor(Theme.muted)
                    }
                    Slider(value: binding(\CanvasNode.speed, fallback: 1.0),
                           in: 0.5...2.0, step: 0.1)
                }
                Text(store.audioModel.trimmingCharacters(in: .whitespaces).isEmpty
                     ? "未配置配音模型，使用本机语音合成（离线、免费，情绪/语速都生效）。去「我的」填配音模型可走远程。"
                     : "已配置配音模型 \(store.audioModel)，生成走远程 /audio/speech；远程只带声音和语速，情绪不生效。")
                    .font(.caption).foregroundColor(Theme.muted)
            }
            Section {
                PrimaryButton(
                    title: node.status == .failed ? "重试配音"
                        : node.audioFile == nil ? "生成配音" : "重新生成配音",
                    icon: "waveform",
                    busy: store.generatingNodeIDs.contains(nodeID)
                        || node.status == .running) {
                    onGenerate()
                }
                .disabled(promptEmpty || node.status == .queued)
                .opacity(promptEmpty ? 0.55 : 1)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                if promptEmpty {
                    Text("先在上面写台词再生成配音。")
                        .font(.caption).foregroundColor(Theme.muted)
                }
                if let errorText {
                    Text(errorText).font(.subheadline).foregroundColor(.red)
                }
            }
            if let file = node.audioFile {
                Section("配音结果") {
                    let fileURL = store.refsDir.appendingPathComponent(file)
                    let fileExists = FileManager.default
                        .fileExists(atPath: fileURL.path)
                    if !fileExists {
                        Label("配音文件已丢失，重新生成、导入或录音。",
                              systemImage: "waveform.badge.exclamationmark")
                            .font(.subheadline).foregroundColor(.orange)
                    }
                    HStack(spacing: 12) {
                        Button {
                            if fileExists {
                                errorText = nil
                                playback.toggle(url: fileURL,
                                                key: nodeID.uuidString)
                            } else {
                                errorText = "配音文件已丢失，播放不了"
                            }
                        } label: {
                            Label(playback.playingKey == nodeID.uuidString
                                  ? "停止" : "播放",
                                  systemImage: playback.playingKey == nodeID.uuidString
                                  ? "stop.circle.fill" : "play.circle.fill")
                                .fontWeight(.semibold)
                        }
                        .foregroundColor(Theme.accent)
                        .disabled(!fileExists)
                        Spacer()
                        ShareLink(item: fileURL) {
                            Label("分享 / 保存", systemImage: "square.and.arrow.up")
                        }
                    }
                    Text("把这个节点连到视频节点，后续时间线合成会用这条配音。")
                        .font(.caption).foregroundColor(Theme.muted)
                }
            }
            Section("导入 / 录音") {
                Button { showImporter = true } label: {
                    Label("导入音频文件", systemImage: "folder")
                }
                .disabled(store.generatingNodeIDs.contains(nodeID))
                Button {
                    toggleRecording()
                } label: {
                    Label(recorder.isRecording ? "停止录音" : "录音",
                          systemImage: recorder.isRecording
                          ? "stop.circle.fill" : "mic.circle")
                        .foregroundColor(recorder.isRecording ? .red : Theme.accent)
                }
                .disabled(store.generatingNodeIDs.contains(nodeID)
                          && !recorder.isRecording)
                Text(store.generatingNodeIDs.contains(nodeID)
                     ? "配音生成中，导入/录音先等它跑完，免得结果互相覆盖。"
                     : "导入或录好的音频会替换当前配音结果。把这个节点连到视频节点，后续时间线合成会用这条配音。")
                    .font(.caption).foregroundColor(Theme.muted)
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [.audio],
                          allowsMultipleSelection: false) { result in
                handleImport(result)
            }
            .onDisappear {
                playback.stop()
                // Closing the sheet mid-recording used to discard the
                // take silently; keep it as the node's配音 instead.
                if recorder.isRecording, let url = recorder.stop() {
                    store.updateNode(projectID: projectID, nodeID: nodeID) {
                        $0.audioFile = url.lastPathComponent
                        $0.status = .done
                        $0.errorMessage = nil
                    }
                }
            }
        }
    }

    private func toggleRecording() {
        if recorder.isRecording {
            if let url = recorder.stop() {
                store.updateNode(projectID: projectID, nodeID: nodeID) {
                    $0.audioFile = url.lastPathComponent
                    $0.status = .done
                    $0.errorMessage = nil
                }
            }
            return
        }
        playback.stop()
        errorText = nil
        let name = "record-\(nodeID.uuidString)-\(Int(Date().timeIntervalSince1970)).m4a"
        let url = store.refsDir.appendingPathComponent(name)
        Task {
            do {
                try await recorder.start(to: url)
            } catch {
                errorText = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            if (error as NSError).code != NSUserCancelledError {
                errorText = "音频导入失败：\(error.localizedDescription)"
            }
            return
        case .success(let urls):
            guard let url = urls.first else { return }
            handleImportFile(url)
        }
    }

    private func handleImportFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.isEmpty ? "m4a" : url.pathExtension
        let name = "import-\(nodeID.uuidString)-\(Int(Date().timeIntervalSince1970)).\(ext)"
        do {
            let data = try Data(contentsOf: url)
            guard !data.isEmpty else {
                errorText = "这个音频文件是空的，换一个再试"
                return
            }
            try data.write(to: store.refsDir.appendingPathComponent(name),
                           options: [.atomic])
            errorText = nil
            store.updateNode(projectID: projectID, nodeID: nodeID) {
                $0.audioFile = name
                $0.status = .done
                $0.errorMessage = nil
            }
        } catch {
            errorText = "音频导入失败：\(error.localizedDescription)"
        }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<CanvasNode, T>,
                            fallback: T) -> Binding<T> {
        Binding(
            get: { node?[keyPath: keyPath] ?? fallback },
            set: { value in
                store.updateNode(projectID: projectID, nodeID: nodeID) {
                    $0[keyPath: keyPath] = value
                }
            })
    }
}
