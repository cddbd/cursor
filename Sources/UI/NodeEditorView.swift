import SwiftUI
import PhotosUI
import AVKit

struct NodeEditorView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    var projectID: UUID
    var nodeID: UUID
    var startConnect: () -> Void

    @State private var title = ""
    @State private var initialTitle = ""
    @State private var prompt = ""
    @State private var ratio = "9:16"
    @State private var duration = 6
    @State private var audio = true
    @State private var pickerItem: PhotosPickerItem? = nil
    @State private var lastFramePickerItem: PhotosPickerItem? = nil
    // Phase 4 generation parameters
    @State private var imageSize = "2K"
    @State private var genCount = 1
    @State private var seedText = ""
    @State private var negativePrompt = ""
    @State private var referenceMode = "reference"
    @State private var cameraMove = ""
    @State private var focalLength = ""
    @State private var loaded = false
    @State private var showDelete = false
    @State private var showDissolve = false
    @State private var showDeleteGroupAll = false
    @State private var showMediaTools = false
    @State private var showDirector = false
    @State private var editorNotice: String? = nil

    private var node: CanvasNode? { store.node(projectID: projectID, nodeID: nodeID) }
    private var project: Project? { store.projects.first(where: { $0.id == projectID }) }

    var body: some View {
        NavigationStack {
            Form {
                if let node {
                    Section("节点") {
                        HStack {
                            Image(systemName: node.kind.icon).foregroundColor(Theme.accent)
                            Text("\(node.kind.label)节点")
                            Spacer()
                            if node.kind.isGeneratable {
                                StatusBadge(status: node.status, progress: node.progress)
                            }
                        }
                        TextField("标题", text: $title).submitLabel(.done)
                        Button {
                            store.updateNode(projectID: projectID,
                                             nodeID: nodeID) {
                                $0.favorite.toggle()
                            }
                        } label: {
                            Label(node.favorite ? "已收藏" : "收藏这个节点",
                                  systemImage: node.favorite
                                      ? "star.fill" : "star")
                                .foregroundColor(node.favorite
                                                 ? .yellow : Theme.accent)
                        }
                    }
                    kindSections(node)
                    Section("连线") {
                        Button {
                            saveFields(); dismiss(); startConnect()
                        } label: {
                            Label("从此节点连到另一个节点", systemImage: "point.topleft.down.curvedto.point.bottomright.up")
                        }
                        if let project {
                            ForEach(project.connections.filter { $0.from == nodeID || $0.to == nodeID }) { conn in
                                HStack {
                                    Text(connLabel(conn, project)).font(.subheadline).lineLimit(1)
                                    Spacer()
                                    Button(role: .destructive) {
                                        store.mutateProject(id: projectID) { $0.connections.removeAll(where: { $0.id == conn.id }) }
                                    } label: { Image(systemName: "trash") }
                                }
                            }
                        }
                    }
                    Section {
                        Button(role: .destructive) { showDelete = true } label: {
                            Label(node.kind == .group ? "删除分组（保留成员）" : "删除节点",
                                  systemImage: "trash")
                        }
                    }
                } else {
                    Text("节点已不存在").foregroundColor(Theme.muted)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .keyboardDoneToolbar()
            .navigationTitle("编辑节点")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { saveFields(); dismiss() }
                }
            }
            .onAppear {
                guard !loaded, let node else { return }
                loaded = true
                title = node.title; initialTitle = node.title
                prompt = node.prompt
                ratio = node.aspectRatio; duration = node.duration; audio = node.generateAudio
                imageSize = node.imageSize
                genCount = node.count
                seedText = node.seed.map { String($0) } ?? ""
                negativePrompt = node.negativePrompt
                referenceMode = node.referenceMode
                cameraMove = node.cameraMove
                focalLength = node.focalLength
            }
            .onChange(of: lastFramePickerItem) { item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data),
                       let jpeg = image.jpegData(compressionQuality: 0.85) {
                        let name = "\(nodeID.uuidString)-last.jpg"
                        try? jpeg.write(to: store.refsDir.appendingPathComponent(name), options: [.atomic])
                        store.updateNode(projectID: projectID, nodeID: nodeID) { $0.lastFrameFile = name }
                    }
                }
            }
            .onChange(of: pickerItem) { item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data),
                       let jpeg = image.jpegData(compressionQuality: 0.85) {
                        let name = "\(nodeID.uuidString).jpg"
                        try? jpeg.write(to: store.refsDir.appendingPathComponent(name), options: [.atomic])
                        store.updateNode(projectID: projectID, nodeID: nodeID) { $0.referenceFile = name }
                    }
                }
            }
            .sheet(isPresented: $showMediaTools) {
                MediaToolsView(projectID: projectID, nodeID: nodeID)
                    .environmentObject(store)
            }
            .sheet(isPresented: $showDirector) {
                DirectorView(projectID: projectID, nodeID: nodeID,
                             initialJSON: node?.directorJSON ?? "")
                    .environmentObject(store)
            }
            .confirmationDialog("删除这个节点？相关连线会一起删掉。",
                                isPresented: $showDelete, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    store.deleteNodes(projectID: projectID, ids: [nodeID])
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            }
            .confirmationDialog("解散分组？成员节点保留在画布上。",
                                isPresented: $showDissolve, titleVisibility: .visible) {
                Button("解散分组", role: .destructive) {
                    store.deleteNodes(projectID: projectID, ids: [nodeID])
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            }
            .confirmationDialog("删除分组和全部成员节点？不可恢复。",
                                isPresented: $showDeleteGroupAll, titleVisibility: .visible) {
                Button("全部删除", role: .destructive) {
                    var ids: Set<UUID> = [nodeID]
                    if let project {
                        for n in project.nodes where n.groupID == nodeID {
                            ids.insert(n.id)
                        }
                    }
                    store.deleteNodes(projectID: projectID, ids: ids)
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    // MARK: Per-kind sections

    @ViewBuilder
    private func kindSections(_ node: CanvasNode) -> some View {
        switch node.kind {
        case .storyboard:
            StoryboardEditorSections(projectID: projectID, nodeID: nodeID)
        case .subject:
            SubjectEditorSections(projectID: projectID, nodeID: nodeID)
        case .group:
            groupSections(node)
        case .markdown:
            Section("Markdown") {
                TextEditor(text: $prompt).frame(minHeight: 160)
            }
            Section("预览") {
                if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("写点 Markdown，这里实时预览。")
                        .font(.subheadline).foregroundColor(Theme.muted)
                } else if let attributed = try? AttributedString(markdown: prompt) {
                    Text(attributed)
                } else {
                    Text(prompt)
                }
            }
        case .audio:
            Section("台词") {
                TextEditor(text: $prompt).frame(minHeight: 100)
            }
            AudioEditorSections(projectID: projectID, nodeID: nodeID) {
                saveFields()
                store.generate(projectID: projectID, nodeID: nodeID)
            }
            if let err = node.errorMessage, node.status == .failed {
                Section { Text(err).foregroundColor(.red).font(.subheadline) }
            }
        case .text:
            Section("内容") {
                TextEditor(text: $prompt).frame(minHeight: 110)
            }
        case .image, .video:
            mediaSections(node)
        case .director:
            directorSections(node)
        }
    }

    @ViewBuilder
    private func directorSections(_ node: CanvasNode) -> some View {
        let scene = DirectorScene.from(json: node.directorJSON)
        Section("3D 导演台") {
            Text(scene.summary).font(.subheadline)
                .foregroundColor(Theme.muted)
            if !scene.characters.isEmpty {
                Text("角色：" + scene.characters.map { $0.name }
                    .joined(separator: "、"))
                    .font(.subheadline).foregroundColor(Theme.muted)
            }
            Button {
                saveFields()
                showDirector = true
            } label: {
                Label("打开导演台（摆站位 / 调机位 / 导出首帧）",
                      systemImage: "cube.transparent")
                    .fontWeight(.semibold)
            }
            .foregroundColor(Theme.accent)
        }
        Section("分镜表") {
            Text(node.prompt.isEmpty
                 ? DirectorExport.shotListText(scene: scene)
                 : node.prompt)
                .font(.subheadline).foregroundColor(Theme.muted)
        }
    }

    @ViewBuilder
    private func mediaSections(_ node: CanvasNode) -> some View {
        Section("提示词") {
            TextEditor(text: $prompt).frame(minHeight: 110)
            if let subjects = project?.subjects, !subjects.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("点 @主体名 插入引用，生成时注入主体设定和参考图")
                        .font(.caption).foregroundColor(Theme.muted)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(subjects) { card in
                                Button {
                                    let token = "@\(card.name)"
                                    if !prompt.contains(token) {
                                        prompt = prompt.isEmpty ? token
                                            : prompt + " " + token
                                    }
                                } label: {
                                    Text("@\(card.name)")
                                        .font(.caption).fontWeight(.medium)
                                        .padding(.horizontal, 10).padding(.vertical, 5)
                                        .background(Theme.card)
                                        .foregroundColor(Theme.accent)
                                        .cornerRadius(999)
                                        .overlay(Capsule().stroke(Theme.cardBorder, lineWidth: 1))
                                }
                            }
                        }
                    }
                }
            }
        }
        Section("参数") {
            Picker("画幅", selection: $ratio) {
                ForEach(AspectOption.all, id: \.self) { Text($0).tag($0) }
            }
            if node.kind == .image {
                Picker("尺寸", selection: $imageSize) {
                    ForEach(ParamCompat.imageSizeOptions, id: \.self) {
                        Text("\($0)（\(ParamCompat.sizeString(imageSize: $0, aspect: ratio))）")
                            .tag($0)
                    }
                }
                Stepper("数量 \(genCount) 张", value: $genCount, in: 1...9)
            }
            if node.kind == .video {
                Stepper("时长 \(duration) 秒", value: $duration, in: 4...30)
                Toggle("生成声音", isOn: $audio)
                Picker("运镜", selection: $cameraMove) {
                    ForEach(ParamCompat.cameraMoves, id: \.self) {
                        Text(ParamCompat.cameraMoveLabel($0)).tag($0)
                    }
                }
                HStack {
                    Text("焦距 / 光圈")
                    Spacer()
                    TextField("如 35mm f/1.8", text: $focalLength)
                        .multilineTextAlignment(.trailing)
                        .autocapitalization(.none).autocorrectionDisabled()
                        .submitLabel(.done)
                        .foregroundColor(Theme.muted)
                }
            }
            Picker("参考模式", selection: $referenceMode) {
                ForEach(ParamCompat.referenceModes, id: \.self) {
                    Text(ParamCompat.referenceModeLabel($0)).tag($0)
                }
            }
            HStack {
                Text("种子")
                Spacer()
                TextField("随机", text: $seedText)
                    .multilineTextAlignment(.trailing)
                    .keyboardType(.numberPad)
                    .submitLabel(.done)
                    .foregroundColor(Theme.muted)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("负面提示词").font(.caption).foregroundColor(Theme.muted)
                TextField("不想出现的画面元素（可选）", text: $negativePrompt)
                    .submitLabel(.done)
            }
            Label(Pricing.nodeLine(
                    kind: node.kind.rawValue,
                    count: node.kind == .image ? genCount : 1,
                    seconds: duration, channel: store.activeChannel),
                  systemImage: "yensign.circle")
                .font(.subheadline).foregroundColor(Theme.accent)
        }
        Section("参考图") {
            if let upstream = store.upstreamImageURL(projectID: projectID, nodeID: nodeID) {
                Label("已连上游图片节点，生成时自动用它作参考", systemImage: "link")
                    .font(.subheadline)
                if let url = URL(string: upstream) {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFit().frame(maxHeight: 180)
                        } else { ProgressView() }
                    }
                }
            }
            if node.referenceFile != nil {
                HStack {
                    Label("已上传参考图", systemImage: "photo.badge.checkmark")
                    Spacer()
                    Button("移除", role: .destructive) {
                        store.updateNode(projectID: projectID, nodeID: nodeID) {
                            $0.referenceFile = nil
                        }
                    }
                }
            }
            PhotosPicker(selection: $pickerItem, matching: .images) {
                Label("从相册选参考图", systemImage: "photo.on.rectangle")
            }
            if referenceMode == "last_frame" || referenceMode == "first_last" {
                if node.lastFrameFile != nil {
                    HStack {
                        Label("已选尾帧图", systemImage: "photo.badge.checkmark")
                        Spacer()
                        Button("移除", role: .destructive) {
                            store.updateNode(projectID: projectID, nodeID: nodeID) {
                                $0.lastFrameFile = nil
                            }
                        }
                    }
                }
                PhotosPicker(selection: $lastFramePickerItem, matching: .images) {
                    Label("从相册选尾帧图", systemImage: "photo.on.rectangle.angled")
                }
                Text(referenceMode == "first_last"
                     ? "首帧用上游/参考图，尾帧用这张，视频在两帧之间过渡。"
                     : "只用尾帧图，视频向这张画面收束。")
                    .font(.caption).foregroundColor(Theme.muted)
            }
            if referenceMode == "full" {
                Text("全能参考：主体卡参考图、上游图和上传参考图会一起带上。")
                    .font(.caption).foregroundColor(Theme.muted)
            }
            if referenceMode == "none" {
                Text("无参考：生成时忽略上游图、主体参考图和上传参考图。")
                    .font(.caption).foregroundColor(Theme.muted)
            }
        }
        Section("媒体工具") {
            Button { saveFields(); showMediaTools = true } label: {
                Label(node.kind == .image
                      ? "裁切 / 标注 / 宫格 / 调色 / 对比 / 全景 / 重绘 / 抠图"
                      : "抽帧 / 封面 / 截取片段 / 视频信息",
                      systemImage: "wand.and.rays")
            }
            if node.kind == .image && node.hasResult {
                Button {
                    Task {
                        if let card = await store.saveNodeAsSubject(
                            projectID: projectID, nodeID: nodeID) {
                            editorNotice = "已存为主体卡 @\(card.name)"
                        } else {
                            editorNotice = "存主体卡失败：节点没有可用图片"
                        }
                    }
                } label: {
                    Label("存为主体卡",
                          systemImage: "person.crop.rectangle")
                }
            }
            if let editorNotice {
                Text(editorNotice).font(.subheadline)
                    .foregroundColor(Theme.accent)
            }
        }
        if let url = node.resultDisplayURL(refsDir: store.refsDir) {
            Section("结果") {
                if node.kind == .image {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFit()
                        } else { ProgressView() }
                    }
                } else {
                    VideoPlayer(player: AVPlayer(url: url)).frame(height: 300)
                }
                ShareLink(item: url) {
                    Label("分享 / 保存", systemImage: "square.and.arrow.up")
                }
                if node.kind == .image && !node.resultURLs.isEmpty {
                    Text("同批生成的另外 \(node.resultURLs.count) 张")
                        .font(.caption).foregroundColor(Theme.muted)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(node.resultURLs, id: \.self) { extra in
                                if let extraURL = URL(string: extra) {
                                    VStack(spacing: 6) {
                                        AsyncImage(url: extraURL) { phase in
                                            if let image = phase.image {
                                                image.resizable()
                                                    .scaledToFill()
                                            } else { ProgressView() }
                                        }
                                        .frame(width: 110, height: 140)
                                        .cornerRadius(10).clipped()
                                        ShareLink(item: extraURL) {
                                            Label("分享", systemImage: "square.and.arrow.up")
                                                .font(.caption)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                if !node.historyURLs.isEmpty {
                    Text("生成历史（点一张恢复为当前结果）")
                        .font(.caption).foregroundColor(Theme.muted)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(Array(node.historyURLs.reversed()),
                                    id: \.self) { historyURL in
                                Button {
                                    restoreHistory(historyURL)
                                } label: {
                                    VStack(spacing: 6) {
                                        if node.kind == .image,
                                           let url = URL(string: historyURL) {
                                            AsyncImage(url: url) { phase in
                                                if let image = phase.image {
                                                    image.resizable()
                                                        .scaledToFill()
                                                } else { ProgressView() }
                                            }
                                            .frame(width: 84, height: 104)
                                            .cornerRadius(10).clipped()
                                        } else {
                                            Image(systemName: "film")
                                                .font(.title)
                                                .foregroundColor(Theme.accent)
                                                .frame(width: 84, height: 104)
                                                .background(Theme.card)
                                                .cornerRadius(10)
                                        }
                                        Text("恢复").font(.caption)
                                            .foregroundColor(Theme.accent)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        if let err = node.errorMessage, node.status == .failed {
            Section { Text(err).foregroundColor(.red).font(.subheadline) }
        }
        Section {
            PrimaryButton(title: node.status == .failed ? "重新生成" : "生成",
                          icon: "wand.and.stars",
                          busy: store.generatingNodeIDs.contains(nodeID)) {
                saveFields()
                store.generate(projectID: projectID, nodeID: nodeID)
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder
    private func groupMembers() -> [CanvasNode] {
        (project?.nodes ?? []).filter { $0.groupID == nodeID }
    }

    private func groupSections(_ node: CanvasNode) -> some View {
        Section("分组") {
            Toggle("折叠（隐藏成员）", isOn: Binding(
                get: { node.collapsed },
                set: { v in store.updateNode(projectID: projectID, nodeID: nodeID) {
                    $0.collapsed = v
                } }))
            Text("拖动分组框会带成员一起移动；把节点拖进框里加入分组，拖出去离开。")
                .font(.caption).foregroundColor(Theme.muted)
        }
        Section("成员（\(groupMembers().count)）") {
            if groupMembers().isEmpty {
                Text("还没有成员。在画布多选节点后点「打组」，或把节点拖进分组框。")
                    .font(.subheadline).foregroundColor(Theme.muted)
            }
            ForEach(groupMembers()) { member in
                HStack(spacing: 8) {
                    Image(systemName: member.kind.icon).foregroundColor(Theme.accent)
                    Text(member.title).lineLimit(1)
                    Spacer()
                    Text(member.kind.label).font(.caption)
                        .foregroundColor(Theme.muted)
                    Button("移出") {
                        store.updateNode(projectID: projectID, nodeID: member.id) {
                            $0.groupID = nil
                        }
                    }
                    .font(.caption)
                }
            }
        }
        Section {
            Button { showDissolve = true } label: {
                Label("解散分组（保留成员）", systemImage: "square.dashed")
            }
            Button(role: .destructive) { showDeleteGroupAll = true } label: {
                Label("删除分组及成员", systemImage: "trash")
            }
        }
    }

    /// Restore a history result as current; the outgoing result
    /// takes its place in history (swap, nothing lost).
    private func restoreHistory(_ historyURL: String) {
        store.updateNode(projectID: projectID, nodeID: nodeID) { node in
            node.historyURLs.removeAll { $0 == historyURL }
            node.historyURLs = HistoryLogic.appending(
                previous: node.resultURL, to: node.historyURLs)
            node.resultURL = historyURL
            node.localResultFile = nil
            node.status = .done
            node.progress = 100
            node.errorMessage = nil
        }
        editorNotice = "已恢复历史结果"
    }

    private func connLabel(_ conn: Connection, _ project: Project) -> String {
        let from = project.nodes.first(where: { $0.id == conn.from })?.title ?? "?"
        let to = project.nodes.first(where: { $0.id == conn.to })?.title ?? "?"
        return "\(from) → \(to)"
    }

    /// Only fields this editor owns are written back, and the title only
    /// when the user actually edited it here — subject/storyboard/group
    /// editors mutate the node directly and must not be reverted.
    private func saveFields() {
        guard let node else { return }
        let kind = node.kind
        store.updateNode(projectID: projectID, nodeID: nodeID) {
            if title != initialTitle && !title.isEmpty {
                $0.title = title
            }
            switch kind {
            case .text, .image, .video, .markdown, .audio:
                $0.prompt = prompt
            case .storyboard, .subject, .group, .director:
                break
            }
            if kind == .image || kind == .video {
                $0.aspectRatio = ratio
                $0.duration = duration
                $0.generateAudio = audio
                $0.imageSize = ParamCompat.sanitizeImageSize(imageSize)
                $0.count = ParamCompat.clampCount(genCount)
                $0.seed = Int(seedText.trimmingCharacters(
                    in: .whitespacesAndNewlines))
                $0.negativePrompt = negativePrompt
                $0.referenceMode = ParamCompat.sanitizeReferenceMode(
                    referenceMode)
                $0.cameraMove = ParamCompat.sanitizeCameraMove(cameraMove)
                $0.focalLength = focalLength
            }
        }
        initialTitle = title
    }
}
