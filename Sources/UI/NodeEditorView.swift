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
    @State private var loaded = false
    @State private var showDelete = false
    @State private var showDissolve = false
    @State private var showDeleteGroupAll = false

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
            if node.kind == .video {
                Stepper("时长 \(duration) 秒", value: $duration, in: 4...30)
                Toggle("生成声音", isOn: $audio)
            }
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
        }
        if let urlStr = node.resultURL, let url = URL(string: urlStr) {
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
            case .storyboard, .subject, .group:
                break
            }
            if kind == .image || kind == .video {
                $0.aspectRatio = ratio
                $0.duration = duration
                $0.generateAudio = audio
            }
        }
        initialTitle = title
    }
}
