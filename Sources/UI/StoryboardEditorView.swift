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
    @State private var noticeText: String? = nil
    @State private var scriptDraft: String? = nil
    @State private var confirmResplit = false
    @State private var pendingImportText: String? = nil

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
            // Local draft: writing through to the store on every
            // keystroke re-saves the whole project per character and
            // can fight the cursor. Saved on disappear / before split.
            TextEditor(text: Binding(
                get: { scriptDraft ?? node.scriptText },
                set: { scriptDraft = $0 }))
                .frame(minHeight: 110)
                .onAppear { if scriptDraft == nil { scriptDraft = node.scriptText } }
                .onDisappear { saveScriptDraft() }
            TextField("粘贴剧本到这里导入", text: $importText, axis: .vertical)
                .lineLimit(2...5)
            HStack(spacing: 12) {
                Button {
                    let text = importText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return }
                    importText = ""
                    requestImport(text)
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
                saveScriptDraft()
                if node.shots.isEmpty { split() }
                else { confirmResplit = true }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            if let errorText {
                Text(errorText).font(.subheadline).foregroundColor(.red)
            }
            if let noticeText {
                Text(noticeText).font(.subheadline).foregroundColor(Theme.accent)
            }
        }
        .confirmationDialog(
            "已有 \(node.shots.count) 镜，AI 拆镜会整表替换（已生成的节点保留在画布上，但不再关联镜头）。",
            isPresented: $confirmResplit, titleVisibility: .visible) {
            Button("替换镜头表", role: .destructive) { split() }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog(
            "导入会覆盖当前剧本文本，继续？",
            isPresented: Binding(
                get: { pendingImportText != nil },
                set: { if !$0 { pendingImportText = nil } }),
            titleVisibility: .visible) {
            Button("覆盖导入", role: .destructive) {
                if let text = pendingImportText { applyImport(text) }
                pendingImportText = nil
            }
            Button("取消", role: .cancel) { pendingImportText = nil }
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

    private func saveScriptDraft() {
        guard let draft = scriptDraft,
              let node, draft != node.scriptText else { return }
        store.updateNode(projectID: projectID, nodeID: nodeID) {
            $0.scriptText = draft
        }
    }

    private func requestImport(_ text: String) {
        let current = (scriptDraft ?? node?.scriptText ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if current.isEmpty || current == text {
            applyImport(text)
        } else {
            pendingImportText = text
        }
    }

    private func applyImport(_ text: String) {
        errorText = nil
        scriptDraft = text
        store.updateNode(projectID: projectID, nodeID: nodeID) {
            $0.scriptText = text
        }
        noticeText = "剧本已导入（\(text.count) 字），点 AI 拆镜生成镜头表"
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            // User cancelling the picker is not an error to report.
            if (error as NSError).code != NSUserCancelledError {
                errorText = "导入失败：\(error.localizedDescription)"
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
        requestImport(text)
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

    /// 首帧/视频 each have their own truth (the linked node's status);
    /// the shot's single legacy status mirrors whichever ran last.
    private func kindStatus(_ shot: Shot, kind: NodeKind) -> String {
        let linkedID = kind == .image ? shot.imageNodeID : shot.videoNodeID
        let nodeStatus = linkedID.flatMap { id in
            project?.nodes.first(where: { $0.id == id })?.status.rawValue
        }
        return ShotOps.kindStatus(linked: linkedID != nil,
                                  nodeStatus: nodeStatus,
                                  legacy: shot.status)
    }

    private func generateShot(_ shot: Shot, kind: NodeKind) {
        store.generateShot(projectID: projectID, storyboardID: nodeID,
                           shotID: shot.id, kind: kind)
        linkShotNodes(shotID: shot.id)
    }

    /// If the video node was created before the first frame, nothing
    /// connected 首帧→视频 and the video would generate without its
    /// first-frame reference. Add the link once both nodes exist.
    private func linkShotNodes(shotID: UUID? = nil) {
        guard let project,
              let sb = project.nodes.first(where: { $0.id == nodeID })
        else { return }
        var pairs: [(UUID, UUID)] = []
        for shot in sb.shots where shotID == nil || shot.id == shotID {
            if let img = shot.imageNodeID, let vid = shot.videoNodeID,
               project.nodes.contains(where: { $0.id == img }),
               project.nodes.contains(where: { $0.id == vid }),
               !project.connections.contains(where: {
                   $0.from == img && $0.to == vid
               }) {
                pairs.append((img, vid))
            }
        }
        guard !pairs.isEmpty else { return }
        store.mutateProject(id: projectID) { p in
            for (img, vid) in pairs
            where !p.connections.contains(where: {
                $0.from == img && $0.to == vid
            }) {
                p.connections.append(Connection(from: img, to: vid))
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
                    shotGenerateButton(shot, kind: .image, label: "首帧",
                                       icon: "photo")
                    shotGenerateButton(shot, kind: .video, label: "视频",
                                       icon: "film")
                    Spacer()
                }
                Text("首帧：\(shotStatusLabel(kindStatus(shot, kind: .image))) · 视频：\(shotStatusLabel(kindStatus(shot, kind: .video)))")
                    .font(.caption).foregroundColor(Theme.muted)
                if !ShotOps.canGenerate(shot, kind: "image")
                    || !ShotOps.canGenerate(shot, kind: "video") {
                    Text("画面和提示词都为空的镜头不能生成，先写一句画面。")
                        .font(.caption).foregroundColor(.orange)
                }
                let unknownRefs = SubjectRef.unresolvedNames(
                    in: shot.subjectRefs, subjects: project?.subjects ?? [])
                if !unknownRefs.isEmpty {
                    Text("关联主体 \(unknownRefs.map { "@\($0)" }.joined(separator: "、")) 没有对应的主体卡，生成时不会注入。")
                        .font(.caption).foregroundColor(.orange)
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
                shotKindIcon(kindStatus(shot, kind: .image))
                shotKindIcon(kindStatus(shot, kind: .video))
            }
        }
    }

    private func shotGenerateButton(_ shot: Shot, kind: NodeKind,
                                    label: String, icon: String) -> some View {
        let status = kindStatus(shot, kind: kind)
        let busy = status == "queued" || status == "running"
        let can = ShotOps.canGenerate(
            shot, kind: kind == .image ? "image" : "video")
        return Button {
            generateShot(shot, kind: kind)
        } label: {
            Label(busy ? "\(label)生成中"
                  : status == "failed" ? "重试\(label)"
                  : status == "done" ? "重新生成\(label)"
                  : "生成\(label)",
                  systemImage: icon)
        }
        .disabled(busy || !can)
        .opacity(busy || !can ? 0.55 : 1)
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
                                    (n.shots[si].subjectRefs + " " + token + " ")
                                        .trimmingCharacters(in: .whitespaces)
                                    + " "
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

    @ViewBuilder
    private func shotKindIcon(_ status: String) -> some View {
        switch status {
        case "done":
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(.green).font(.caption)
        case "running", "queued":
            ProgressView().scaleEffect(0.7)
        case "failed":
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundColor(.red).font(.caption)
        default:
            Image(systemName: "circle")
                .foregroundColor(Theme.muted).font(.caption)
        }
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
        let imageReady = node.shots.filter {
            ShotOps.canGenerate($0, kind: "image")
        }.count
        let videoReady = node.shots.filter {
            ShotOps.canGenerate($0, kind: "video")
        }.count
        let avgSeconds = node.shots.isEmpty ? 6
            : max(4, Int((Double(ShotOps.totalDuration(node.shots))
                          / Double(node.shots.count)).rounded()))
        let batchActive = store.batchSummary?.projectID == projectID
            && store.batchSummary?.isActive == true
        return Section("批量生成") {
            // 首帧 and 视频 are separate batches with separate
            // buttons, so price them separately — one combined
            // estimate implied both would run.
            if !node.shots.isEmpty {
                Text("批量首帧（\(imageReady)/\(node.shots.count) 镜可生成）：\n"
                     + Pricing.summary(images: imageReady, videos: 0,
                                       avgSeconds: avgSeconds,
                                       channel: store.activeChannel))
                    .font(.caption).foregroundColor(Theme.muted)
                Text("批量视频（\(videoReady)/\(node.shots.count) 镜可生成）：\n"
                     + Pricing.summary(images: 0, videos: videoReady,
                                       avgSeconds: avgSeconds,
                                       channel: store.activeChannel))
                    .font(.caption).foregroundColor(Theme.muted)
                if imageReady < node.shots.count
                    || videoReady < node.shots.count {
                    Text("提示词和画面都为空的镜头批量时会跳过，先补画面描述。")
                        .font(.caption).foregroundColor(.orange)
                }
            }
            HStack(spacing: 12) {
                Button {
                    let r = store.batchGenerateShots(
                        projectID: projectID,
                        storyboardID: nodeID, kind: .image)
                    linkShotNodes()
                    noticeText = "首帧已排队 \(r.queued) 镜"
                        + (r.skipped > 0
                           ? "，跳过 \(r.skipped) 镜（提示词和画面都为空）"
                           : "")
                        + "，并发上限 3，进度在画布底部批量条看"
                } label: {
                    Label("批量生成全部首帧", systemImage: "photo.stack")
                }
                .disabled(node.shots.isEmpty || batchActive)
                Button {
                    let r = store.batchGenerateShots(
                        projectID: projectID,
                        storyboardID: nodeID, kind: .video)
                    linkShotNodes()
                    noticeText = "视频已排队 \(r.queued) 镜"
                        + (r.skipped > 0
                           ? "，跳过 \(r.skipped) 镜（提示词和画面都为空）"
                           : "")
                        + "，并发上限 3，进度在画布底部批量条看"
                } label: {
                    Label("批量生成全部视频", systemImage: "film.stack")
                }
                .disabled(node.shots.isEmpty || batchActive)
            }
            .font(.subheadline).foregroundColor(Theme.accent)
            .opacity(batchActive ? 0.55 : 1)
            if batchActive {
                Text("批量生成进行中，等这一批跑完或在画布底部取消后再批量。")
                    .font(.caption).foregroundColor(Theme.muted)
            }
            Button {
                noticeText = store.addNodeToTimeline(
                    projectID: projectID, nodeID: nodeID)
                    ? "已按镜头顺序加入时间线（台词作字幕），回画布点「时间线」合并导出"
                    : "没能加入时间线：先生成镜头视频再合并成片"
            } label: {
                Label("合并成片（加入时间线）", systemImage: "timeline.selection")
            }
            .font(.subheadline).foregroundColor(Theme.accent)
            .disabled(node.shots.isEmpty)
            Text("并发上限 3，进度在画布底部批量条看；生成的节点排在分镜表右侧。")
                .font(.caption).foregroundColor(Theme.muted)
        }
    }
}
