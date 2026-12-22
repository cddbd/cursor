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
    @State private var prompt = ""
    @State private var ratio = "9:16"
    @State private var duration = 6
    @State private var audio = true
    @State private var pickerItem: PhotosPickerItem? = nil
    @State private var loaded = false
    @State private var showDelete = false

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
                            if node.kind != .text {
                                StatusBadge(status: node.status, progress: node.progress)
                            }
                        }
                        TextField("标题", text: $title).submitLabel(.done)
                    }
                    Section(node.kind == .text ? "内容" : "提示词") {
                        TextEditor(text: $prompt).frame(minHeight: 110)
                    }
                    if node.kind != .text {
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
                            Label("删除节点", systemImage: "trash")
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
                title = node.title; prompt = node.prompt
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
                    store.mutateProject(id: projectID) { p in
                        p.nodes.removeAll(where: { $0.id == nodeID })
                        p.connections.removeAll(where: { $0.from == nodeID || $0.to == nodeID })
                    }
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private func connLabel(_ conn: Connection, _ project: Project) -> String {
        let from = project.nodes.first(where: { $0.id == conn.from })?.title ?? "?"
        let to = project.nodes.first(where: { $0.id == conn.to })?.title ?? "?"
        return "\(from) → \(to)"
    }
    private func saveFields() {
        store.updateNode(projectID: projectID, nodeID: nodeID) {
            $0.title = title.isEmpty ? $0.title : title
            $0.prompt = prompt
            $0.aspectRatio = ratio
            $0.duration = duration
            $0.generateAudio = audio
        }
    }
}
