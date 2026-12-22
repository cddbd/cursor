import SwiftUI
import UniformTypeIdentifiers

/// 分镜脚本节点编辑区：剧本导入（粘贴 / txt / md / docx）、AI 拆镜、
/// 镜头表（增删/拖动排序）、逐镜生成首帧/视频、批量生成。
/// Rendered as Form sections inside NodeEditorView.
struct StoryboardEditorSections: View {
    @EnvironmentObject var store: AppStore
    var projectID: UUID
    var nodeID: UUID

    @State private var importText = ""
    @State private var showImporter = false
    @State private var splitting = false
    @State private var errorText: String? = nil

    private var node: CanvasNode? { store.node(projectID: projectID, nodeID: nodeID) }
    private var project: Project? { store.project(id: projectID) }

    var body: some View {
        if let node {
            scriptSection(node)
            shotsSection(node)
            batchSection(node)
        }
    }

    // MARK: Script import + AI split

    private func scriptSection(_ node: CanvasNode) -> some View {
        Section("剧本") {
            TextEditor(text: Binding(
                get: { node.scriptText },
                set: { v in store.updateNode(projectID: projectID, nodeID: nodeID) {
                    $0.scriptText = v
                } }))
                .frame(minHeight: 110)
            TextField("粘贴剧本到这里导入", text: $importText, axis: .vertical)
                .lineLimit(2...5)
            HStack(spacing: 12) {
                Button {
                    let text = importText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return }
                    store.updateNode(projectID: projectID, nodeID: nodeID) {
                        $0.scriptText = text
                    }
                    importText = ""
                } label: {
                    Label("导入粘贴文本", systemImage: "doc.on.clipboard")
                }
                .disabled(importText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button { showImporter = true } label: {
                    Label("导入文件", systemImage: "folder")
                }
            }
            .font(.subheadline)
            Text("支持 txt / md / docx。导入后点 AI 拆镜生成镜头表。")
                .font(.caption).foregroundColor(Theme.muted)
            PrimaryButton(title: splitting ? "AI 拆镜中…" : "AI 拆镜",
                          icon: "sparkles", busy: splitting) {
                split()
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            if let errorText {
                Text(errorText).font(.subheadline).foregroundColor(.red)
            }
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: Self.importTypes,
                      allowsMultipleSelection: false) { result in
            handleImport(result)
        }
    }

    private static var importTypes: [UTType] {
        var types: [UTType] = [.plainText, .text]
        if let md = UTType(filenameExtension: "md") { types.append(md) }
        if let docx = UTType(filenameExtension: "docx") { types.append(docx) }
        return types
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            errorText = "文件读不出来，换个文件再试"
            return
        }
        let ext = url.pathExtension.lowercased()
        let text: String?
        if ext == "docx" {
            text = ScriptImport.docxText(from: data)
        } else if let raw = String(data: data, encoding: .utf8) {
            text = ext == "md" ? ScriptImport.plainText(fromMarkdown: raw) : raw
        } else {
            text = String(data: data, encoding: .isoLatin1)
        }
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorText = "没从文件里读到文本（docx 只支持标准 Word 文档）"
            return
        }
        errorText = nil
        store.updateNode(projectID: projectID, nodeID: nodeID) {
            $0.scriptText = text
        }
    }

    private func split() {
        splitting = true
        errorText = nil
        Task {
            do {
                try await store.aiSplitStoryboard(projectID: projectID, nodeID: nodeID)
            } catch {
                errorText = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
            splitting = false
        }
    }

    // MARK: Shot table

    private func shotsSection(_ node: CanvasNode) -> some View {
        Section {
            if node.shots.isEmpty {
                Text("还没有镜头。导入剧本 AI 拆镜，或者手动加一镜。")
                    .font(.subheadline).foregroundColor(Theme.muted)
            }
            ForEach(node.shots) { shot in
                shotRow(shot)
            }
            .onDelete { offsets in
                store.updateNode(projectID: projectID, nodeID: nodeID) { n in
                    var shots = n.shots
                    for idx in offsets.sorted(by: >) {
                        shots = ShotOps.delete(shots, at: idx)
                    }
                    n.shots = shots
                }
            }
            .onMove { source, destination in
                guard let from = source.first else { return }
                store.updateNode(projectID: projectID, nodeID: nodeID) { n in
                    n.shots = ShotOps.move(n.shots, from: from, to: destination)
                }
            }
            Button {
                store.updateNode(projectID: projectID, nodeID: nodeID) { n in
                    n.shots = ShotOps.add(n.shots)
                }
            } label: {
                Label("加一镜", systemImage: "plus.circle")
            }
        } header: {
            HStack {
                Text("镜头表（\(node.shots.count) 镜 · 共 \(ShotOps.totalDuration(node.shots)) 秒）")
                Spacer()
                EditButton().font(.caption)
            }
        }
    }

    private func shotRow(_ shot: Shot) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                shotField("画面", shotID: shot.id, keyPath: \Shot.visual)
                shotField("台词", shotID: shot.id, keyPath: \Shot.dialogue)
                shotField("图片提示词（首帧）", shotID: shot.id, keyPath: \Shot.imagePrompt)
                shotField("视频提示词", shotID: shot.id, keyPath: \Shot.videoPrompt)
                shotField("关联主体（@名字）", shotID: shot.id, keyPath: \Shot.subjectRefs)
                Stepper("时长 \(shot.duration) 秒",
                        value: shotBinding(shot.id, \Shot.duration, fallback: 6),
                        in: 4...15)
                if let subjects = project?.subjects, !subjects.isEmpty {
                    subjectChips(shot: shot, subjects: subjects)
                }
                HStack(spacing: 10) {
                    Button {
                        store.generateShot(projectID: projectID,
                                           storyboardID: nodeID,
                                           shotID: shot.id, kind: .image)
                    } label: {
                        Label("生成首帧", systemImage: "photo")
                    }
                    Button {
                        store.generateShot(projectID: projectID,
                                           storyboardID: nodeID,
                                           shotID: shot.id, kind: .video)
                    } label: {
                        Label("生成视频", systemImage: "film")
                    }
                    Spacer()
                    Text(shotStatusLabel(shot.status))
                        .font(.caption).foregroundColor(Theme.muted)
                }
                .font(.subheadline).foregroundColor(Theme.accent)
                if shot.imageNodeID != nil || shot.videoNodeID != nil {
                    Text(linkedText(shot)).font(.caption2)
                        .foregroundColor(Theme.muted)
                }
            }
            .padding(.vertical, 4)
        } label: {
            HStack(spacing: 8) {
                Text("镜头\(shot.no)").font(.subheadline).fontWeight(.semibold)
                Text(shot.visual.isEmpty ? "（未写画面）" : shot.visual)
                    .font(.subheadline).foregroundColor(Theme.muted).lineLimit(1)
                Spacer()
                Text("\(shot.duration)s").font(.caption).foregroundColor(Theme.muted)
                if shot.status == "done" {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green).font(.caption)
                } else if shot.status == "running" || shot.status == "queued" {
                    ProgressView().scaleEffect(0.7)
                } else if shot.status == "failed" {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundColor(.red).font(.caption)
                }
            }
        }
    }

    private func shotField(_ label: String, shotID: UUID,
                           keyPath: WritableKeyPath<Shot, String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundColor(Theme.muted)
            TextField(label, text: shotBinding(shotID, keyPath, fallback: ""),
                      axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
        }
    }

    private func subjectChips(shot: Shot, subjects: [SubjectCard]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(subjects) { card in
                    Button {
                        store.updateNode(projectID: projectID, nodeID: nodeID) { n in
                            guard let si = n.shots.firstIndex(where: { $0.id == shot.id })
                            else { return }
                            let token = "@\(card.name)"
                            if !n.shots[si].subjectRefs.contains(token) {
                                n.shots[si].subjectRefs =
                                    (n.shots[si].subjectRefs + " " + token)
                                        .trimmingCharacters(in: .whitespaces)
                            }
                        }
                    } label: {
                        Text("@\(card.name)").font(.caption).fontWeight(.medium)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Theme.card).foregroundColor(Theme.accent)
                            .cornerRadius(999)
                            .overlay(Capsule().stroke(Theme.cardBorder, lineWidth: 1))
                    }
                }
            }
        }
    }

    private func shotBinding<T>(_ shotID: UUID,
                                _ keyPath: WritableKeyPath<Shot, T>,
                                fallback: T) -> Binding<T> {
        Binding(
            get: {
                node?.shots.first(where: { $0.id == shotID })?[keyPath: keyPath]
                    ?? fallback
            },
            set: { value in
                store.updateNode(projectID: projectID, nodeID: nodeID) { n in
                    guard let si = n.shots.firstIndex(where: { $0.id == shotID })
                    else { return }
                    n.shots[si][keyPath: keyPath] = value
                }
            })
    }

    private func shotStatusLabel(_ status: String) -> String {
        switch status {
        case "queued": return "排队中"
        case "running": return "生成中"
        case "done": return "已完成"
        case "failed": return "失败，可重试"
        default: return "未生成"
        }
    }

    private func linkedText(_ shot: Shot) -> String {
        var parts: [String] = []
        if shot.imageNodeID != nil { parts.append("首帧节点已建") }
        if shot.videoNodeID != nil { parts.append("视频节点已建") }
        return parts.joined(separator: " · ") + "（在画布上看结果）"
    }

    // MARK: Batch

    private func batchSection(_ node: CanvasNode) -> some View {
        Section("批量生成") {
            Text(Pricing.summary(
                    images: node.shots.count,
                    videos: node.shots.count,
                    avgSeconds: node.shots.isEmpty ? 6
                        : max(4, ShotOps.totalDuration(node.shots)
                              / node.shots.count),
                    channel: store.activeChannel)
                 + "\n" + QuoteEstimate(
                    images: node.shots.count,
                    videos: node.shots.count,
                    avgVideoSeconds: node.shots.isEmpty ? 6
                        : max(4, ShotOps.totalDuration(node.shots)
                              / node.shots.count)).summary)
                .font(.caption).foregroundColor(Theme.muted)
            HStack(spacing: 12) {
                Button {
                    store.batchGenerateShots(projectID: projectID,
                                             storyboardID: nodeID, kind: .image)
                } label: {
                    Label("批量生成全部首帧", systemImage: "photo.stack")
                }
                .disabled(node.shots.isEmpty)
                Button {
                    store.batchGenerateShots(projectID: projectID,
                                             storyboardID: nodeID, kind: .video)
                } label: {
                    Label("批量生成全部视频", systemImage: "film.stack")
                }
                .disabled(node.shots.isEmpty)
            }
            .font(.subheadline).foregroundColor(Theme.accent)
            Text("并发上限 3，进度在画布底部批量条看；生成的节点排在分镜表右侧。")
                .font(.caption).foregroundColor(Theme.muted)
        }
    }
}
