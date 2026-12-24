import SwiftUI
import UIKit
import PhotosUI
import AVKit
import UniformTypeIdentifiers

/// 画布只在打开某个项目后出现（从项目列表或助手 push 进来），不是顶级页签。
struct CanvasView: View {
    @EnvironmentObject var store: AppStore
    var projectID: UUID
    var goAssistant: () -> Void
    private var project: Project? { store.project(id: projectID) }
    @State private var offset = CGSize(width: 20, height: 20)
    @State private var lastOffset = CGSize(width: 20, height: 20)
    @State private var scale: CGFloat = 0.62
    @State private var lastScale: CGFloat = 0.62
    @State private var editingNodeID: UUID? = nil
    @State private var connectFromID: UUID? = nil
    @State private var dragStart: [UUID: CGPoint] = [:]
    @State private var fittedProjectID: UUID? = nil
    @State private var viewportSize = CGSize(width: 390, height: 700)
    @State private var handledFocusToken = 0
    @State private var panStart: CGSize? = nil
    @State private var zoomStart: (scale: CGFloat, offset: CGSize)? = nil
    @State private var multiSelect = false
    @State private var selectedIDs: Set<UUID> = []
    @State private var showSubjectLibrary = false
    @State private var showTimeline = false
    @State private var mediaToolsNodeID: UUID? = nil
    @State private var showGroupImporter = false
    @State private var canvasNotice: String? = nil
    @State private var showSkills = false
    @State private var showReview = false
    @State private var templateSave: TemplateSaveRequest? = nil
    @State private var pinchActive = false
    @State private var pendingDeleteIDs: Set<UUID>? = nil
    @State private var uncertainRetryNodeID: UUID? = nil
    @State private var deletedSnapshot: (nodes: [CanvasNode],
                                        connections: [Connection],
                                        memberGroupIDs: [UUID: UUID])? = nil

    private struct TemplateSaveRequest: Identifiable {
        var id = UUID()
        var nodeIDs: Set<UUID>
        var name: String
    }

    private let nodeW: CGFloat = 210
    private let nodeH: CGFloat = 250

    private func nodeSize(_ node: CanvasNode) -> CGSize {
        if node.kind == .group {
            return CGSize(width: CGFloat(max(240, node.groupW)),
                          height: node.collapsed ? 76 : CGFloat(max(160, node.groupH)))
        }
        return CGSize(width: nodeW, height: nodeH)
    }

    /// Members of collapsed groups are hidden (group frame stays).
    private func hiddenIDs(_ project: Project) -> Set<UUID> {
        let collapsed = Set(project.nodes
            .filter { $0.kind == .group && $0.collapsed }.map { $0.id })
        guard !collapsed.isEmpty else { return [] }
        return Set(project.nodes
            .filter { $0.groupID.map { collapsed.contains($0) } ?? false }
            .map { $0.id })
    }

    /// World rects of nodes the user can actually see (collapsed-group
    /// members excluded, real sizes) — fit/visibility must use these,
    /// not every node at card size.
    private func visibleRects(_ project: Project) -> [CGRect] {
        let hidden = hiddenIDs(project)
        return project.nodes
            .filter { !hidden.contains($0.id) }
            .map { node in
                let size = nodeSize(node)
                return CGRect(x: node.x, y: node.y,
                              width: Double(size.width),
                              height: Double(size.height))
            }
    }

    /// Selection must only count nodes that still exist.
    private func pruneSelection() {
        guard let project else { selectedIDs = []; return }
        let existing = Set(project.nodes.map { $0.id })
        selectedIDs.formIntersection(existing)
        if let connectFromID, !existing.contains(connectFromID) {
            self.connectFromID = nil
        }
    }

    /// Delete with an undo snapshot (desktop has undo/redo; the phone
    /// approximation is undo-delete, which covers the destructive
    /// case without reverting generation results).
    private func deleteWithUndo(ids: Set<UUID>) {
        guard let project, !ids.isEmpty else { return }
        let nodes = project.nodes.filter { ids.contains($0.id) }
        guard !nodes.isEmpty else { return }
        let conns = project.connections.filter {
            ids.contains($0.from) || ids.contains($0.to)
        }
        // Surviving members of a deleted group get groupID cleared by
        // deleteNodes; remember it so undo can put them back.
        var memberGroupIDs: [UUID: UUID] = [:]
        for node in project.nodes where !ids.contains(node.id) {
            if let gid = node.groupID, ids.contains(gid) {
                memberGroupIDs[node.id] = gid
            }
        }
        deletedSnapshot = (nodes, conns, memberGroupIDs)
        store.deleteNodes(projectID: projectID, ids: ids)
        selectedIDs.subtract(ids)
        if multiSelect && selectedIDs.isEmpty { multiSelect = false }
        pruneSelection()
    }

    @ViewBuilder
    private var undoDeleteBar: some View {
        if let snapshot = deletedSnapshot {
            HStack(spacing: 10) {
                Image(systemName: "trash").foregroundColor(Theme.muted)
                Text("已删除 \(snapshot.nodes.count) 个节点")
                    .font(.subheadline).foregroundColor(.white)
                Spacer()
                Button("撤销") {
                    store.mutateProject(id: projectID) { p in
                        let existing = Set(p.nodes.map { $0.id })
                        for node in snapshot.nodes
                        where !existing.contains(node.id) {
                            p.nodes.append(node)
                        }
                        let connIDs = Set(p.connections.map { $0.id })
                        let nodeIDs = Set(p.nodes.map { $0.id })
                        for conn in snapshot.connections
                        where !connIDs.contains(conn.id)
                            && nodeIDs.contains(conn.from)
                            && nodeIDs.contains(conn.to) {
                            p.connections.append(conn)
                        }
                        // Members whose group was deleted had groupID
                        // cleared; restore it when the group is back.
                        for (memberID, gid) in snapshot.memberGroupIDs {
                            if let ni = p.nodes.firstIndex(
                                where: { $0.id == memberID }),
                               p.nodes.contains(where: { $0.id == gid }) {
                                p.nodes[ni].groupID = gid
                            }
                        }
                    }
                    deletedSnapshot = nil
                    canvasNotice = "已恢复删除的节点"
                }
                .font(.subheadline).fontWeight(.semibold)
                .foregroundColor(Theme.accent)
                Button { deletedSnapshot = nil } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .foregroundColor(Theme.muted)
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(Theme.card).cornerRadius(14)
            .overlay(RoundedRectangle(cornerRadius: 14)
                .stroke(Theme.cardBorder, lineWidth: 1))
        }
    }

    var body: some View {
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    Theme.bg.ignoresSafeArea()
                        .contentShape(Rectangle())
                        .gesture(panGesture)
                    grid(size: geo.size)
                    if let project {
                        let hidden = hiddenIDs(project)
                        connectionsLayer(project, hidden: hidden)
                        // Groups render first, as dashed frames behind members.
                        ForEach(project.nodes.filter { $0.kind == .group }) { node in
                            groupCard(node, project: project)
                                .frame(width: nodeSize(node).width,
                                       height: nodeSize(node).height)
                                .scaleEffect(scale)
                                .position(x: offset.width + (CGFloat(node.x) + nodeSize(node).width / 2) * scale,
                                          y: offset.height + (CGFloat(node.y) + nodeSize(node).height / 2) * scale)
                        }
                        ForEach(project.nodes.filter {
                            $0.kind != .group && !hidden.contains($0.id)
                        }) { node in
                            nodeCard(node, project: project)
                                .frame(width: nodeW, height: nodeH)
                                .scaleEffect(scale)
                                .position(x: offset.width + (CGFloat(node.x) + nodeW / 2) * scale,
                                          y: offset.height + (CGFloat(node.y) + nodeH / 2) * scale)
                        }
                        if project.nodes.isEmpty {
                            emptyState(size: geo.size)
                        }
                    }
                    if project == nil {
                        VStack(spacing: 12) {
                            Image(systemName: "folder.badge.questionmark")
                                .font(.largeTitle).foregroundColor(Theme.muted)
                            Text("这个项目已不存在").font(.headline).foregroundColor(.white)
                            Button { goAssistant() } label: {
                                Label("回助手", systemImage: "sparkles").fontWeight(.semibold)
                            }.foregroundColor(Theme.accent)
                        }
                        .frame(width: geo.size.width, height: geo.size.height)
                    }
                    if let connectFromID {
                        HStack {
                            Image(systemName: "point.topleft.down.curvedto.point.bottomright.up")
                            Text("从「\(project?.nodes.first(where: { $0.id == connectFromID })?.title ?? "节点")」连到…点目标节点完成，点自己取消")
                                .font(.subheadline).lineLimit(2)
                            Spacer()
                            Button("取消") { self.connectFromID = nil }
                        }
                        .padding(12).background(Theme.accent).foregroundColor(.white)
                        .cornerRadius(14).padding(14)
                    }
                }
                // Pinch must work wherever the fingers land — zoom was
                // attached to the background only, so pinching over a
                // node (most of the screen when zoomed in) did nothing.
                // Pan/node-drag check pinchActive and stand down.
                .simultaneousGesture(zoomGesture)
                .overlay(alignment: .bottom) {
                    VStack(spacing: 10) {
                        undoDeleteBar
                        workflowBar
                        batchBar
                        if multiSelect { multiSelectBar }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, multiSelect ? 18 : 28)
                }
                .overlay(alignment: .bottomTrailing) {
                    if let project, !project.nodes.isEmpty, !multiSelect {
                        Button { fit(size: viewportSize) } label: {
                            Label("回到节点", systemImage: "scope")
                                .font(.subheadline).fontWeight(.semibold)
                                .padding(.horizontal, 14).padding(.vertical, 10)
                                .background(Theme.card).foregroundColor(Theme.accent)
                                .cornerRadius(13)
                                .overlay(RoundedRectangle(cornerRadius: 13)
                                    .stroke(Theme.cardBorder, lineWidth: 1))
                        }
                        .padding(.trailing, 16)
                        // Sit above the batch/workflow bars instead of
                        // vanishing exactly while they are on screen.
                        .padding(.bottom, (store.batchSummary?.isActive == true
                                           || store.workflowRun?.running == true)
                                 ? 92 : 28)
                    }
                }
                .onAppear {
                    viewportSize = geo.size
                    store.currentProjectID = projectID
                    // 镜头保证：首次打开对准节点；之后保留用户自己的
                    // 平移/缩放（桌面版保留 viewport），只在镜头里
                    // 一个节点都看不到时才强制重新对准。
                    if !applyPendingFocus(size: geo.size),
                       fittedProjectID != projectID {
                        fit(size: geo.size)
                    }
                    ensureNodesVisible(size: geo.size)
                    pruneSelection()
                }
                .onChange(of: geo.size) { newSize in
                    viewportSize = newSize
                    if fittedProjectID != projectID { fit(size: newSize) }
                }
                .onChange(of: store.canvasFocusToken) { _ in
                    applyPendingFocus(size: geo.size)
                }
            }
            .navigationTitle(project?.name ?? "画布")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { showTimeline = true } label: {
                        Label("时间线", systemImage: "timeline.selection")
                            .font(.subheadline).fontWeight(.semibold)
                    }
                    .foregroundColor(Theme.accent)
                    Button { fit(size: viewportSize) } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }
                    Menu {
                        Section("添加节点") {
                            ForEach(NodeKind.allCases, id: \.self) { kind in
                                Button { addNode(kind) } label: {
                                    Label("\(kind.label)节点", systemImage: kind.icon)
                                }
                            }
                        }
                        Section {
                            Button {
                                multiSelect.toggle()
                                if !multiSelect { selectedIDs = [] }
                            } label: {
                                Label(multiSelect ? "退出多选" : "进入多选",
                                      systemImage: "checkmark.circle")
                            }
                            Button { showSubjectLibrary = true } label: {
                                Label("主体库", systemImage: "person.crop.rectangle")
                            }
                        }
                        Section("工作流") {
                            Button { runWholeCanvas() } label: {
                                Label("运行全部工作流",
                                      systemImage: "play.circle")
                            }
                            Button { showSkills = true } label: {
                                Label("技能 / 工作流 / 案例",
                                      systemImage: "graduationcap")
                            }
                        }
                        Section("审片") {
                            Button { showReview = true } label: {
                                Label("审片（抽帧看构图/一致性）",
                                      systemImage: "eye")
                            }
                        }
                        Section("导入导出") {
                            Button { showGroupImporter = true } label: {
                                Label("导入分组到画布",
                                      systemImage: "square.and.arrow.down")
                            }
                            Button {
                                store.prepareProjectExportShare(
                                    projectID: projectID)
                            } label: {
                                Label("导出工程包 .zip",
                                      systemImage: "shippingbox")
                            }
                        }
                    } label: {
                        Image(systemName: "plus.circle.fill").font(.title3)
                    }
                }
            }
            .toolbar(.hidden, for: .tabBar)
            .sheet(item: Binding(
                get: { editingNodeID.map { IdentifiedID(id: $0) } },
                set: { editingNodeID = $0?.id })) { item in
                NodeEditorView(projectID: projectID, nodeID: item.id,
                               startConnect: { connectFromID = item.id })
                    .environmentObject(store)
            }
            .sheet(isPresented: $showSubjectLibrary) {
                SubjectLibraryView(projectID: projectID)
                    .environmentObject(store)
            }
            .fullScreenCover(isPresented: $showTimeline) {
                TimelineView(projectID: projectID)
                    .environmentObject(store)
            }
            .sheet(isPresented: $showReview) {
                ReviewView(projectID: projectID)
                    .environmentObject(store)
            }
            .sheet(isPresented: $showSkills) {
                NavigationStack {
                    SkillsView(
                        initialTab: 1,
                        openProject: { pid in
                            // Already on this canvas: just close and
                            // let canvasFocus frame the new group.
                            if pid != projectID {
                                store.pendingOpenProjectID = pid
                            }
                        },
                        onClose: { showSkills = false })
                        .environmentObject(store)
                }
            }
            .alert("存为工作流模板", isPresented: Binding(
                get: { templateSave != nil },
                set: { if !$0 { templateSave = nil } })) {
                TextField("模板名", text: Binding(
                    get: { templateSave?.name ?? "" },
                    set: { newName in
                        if var request = templateSave {
                            request.name = newName
                            templateSave = request
                        }
                    }))
                Button("取消", role: .cancel) { templateSave = nil }
                Button("保存") {
                    if let request = templateSave {
                        let name = request.name
                            .trimmingCharacters(in: .whitespaces)
                        if let saved = store.saveWorkflowTemplate(
                            name: name.isEmpty ? "我的工作流" : name,
                            projectID: projectID,
                            nodeIDs: request.nodeIDs) {
                            canvasNotice = "已存为工作流模板「\(saved.name)」（\(saved.nodes.count) 个节点），在技能页工作流里套用"
                        } else {
                            canvasNotice = "存模板失败：先选中节点或分组"
                        }
                        selectedIDs = []; multiSelect = false
                    }
                    templateSave = nil
                }
            } message: {
                Text("节点标题、提示词、相对位置和连线会存成模板，可套用到其他项目。")
            }
            .confirmationDialog(
                "上次提交结果不确定，可能已经计费。重新生成会再次提交，可能重复扣费。先去渠道后台核对任务再决定。",
                isPresented: Binding(
                    get: { uncertainRetryNodeID != nil },
                    set: { if !$0 { uncertainRetryNodeID = nil } }),
                titleVisibility: .visible) {
                Button("仍要重新生成", role: .destructive) {
                    if let id = uncertainRetryNodeID {
                        store.generate(projectID: projectID, nodeID: id)
                    }
                    uncertainRetryNodeID = nil
                }
                Button("取消", role: .cancel) {
                    uncertainRetryNodeID = nil
                }
            }
            .confirmationDialog(
                "删除选中的节点？相关连线会一起删掉。",
                isPresented: Binding(
                    get: { pendingDeleteIDs != nil },
                    set: { if !$0 { pendingDeleteIDs = nil } }),
                titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    if let ids = pendingDeleteIDs { deleteWithUndo(ids: ids) }
                    pendingDeleteIDs = nil
                }
                Button("取消", role: .cancel) { pendingDeleteIDs = nil }
            }
            .sheet(item: Binding(
                get: { mediaToolsNodeID.map { IdentifiedID(id: $0) } },
                set: { mediaToolsNodeID = $0?.id })) { item in
                MediaToolsView(projectID: projectID, nodeID: item.id)
                    .environmentObject(store)
            }
            .fileImporter(isPresented: $showGroupImporter,
                          allowedContentTypes: [.json],
                          allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    do {
                        let count = try store.importGroupFile(
                            url: url, into: projectID)
                        canvasNotice = "已导入分组（\(count) 个节点）"
                    } catch {
                        canvasNotice = "导入分组失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
                    }
                case .failure(let error):
                    canvasNotice = "导入分组失败：\(error.localizedDescription)"
                }
            }
            .overlay(alignment: .top) {
                if let canvasNotice {
                    Text(canvasNotice).font(.subheadline)
                        .foregroundColor(.white)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(Theme.card).cornerRadius(12)
                        .overlay(RoundedRectangle(cornerRadius: 12)
                            .stroke(Theme.cardBorder, lineWidth: 1))
                        .padding(.top, 54).padding(.horizontal, 16)
                        .onTapGesture { self.canvasNotice = nil }
                }
            }
    }

    private struct IdentifiedID: Identifiable { var id: UUID }

    private func emptyState(size: CGSize) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "plus.square.dashed")
                .font(.largeTitle).foregroundColor(Theme.muted)
            Text("这个项目还没有节点")
                .font(.headline).foregroundColor(.white)
            Text("让助手一句话拆分镜建节点\n或者自己加一个节点开始")
                .multilineTextAlignment(.center).font(.subheadline)
                .foregroundColor(Theme.muted)
            Button { goAssistant() } label: {
                Label("让助手生成分镜", systemImage: "sparkles")
                    .fontWeight(.semibold)
                    .padding(.horizontal, 18).padding(.vertical, 11)
                    .background(Theme.accent).foregroundColor(.white)
                    .cornerRadius(13)
            }
            HStack(spacing: 10) {
                Button { addNode(.text) } label: { Label("文字", systemImage: "text.alignleft") }
                Button { addNode(.image) } label: { Label("图片", systemImage: "photo") }
                Button { addNode(.video) } label: { Label("视频", systemImage: "film") }
            }
            .font(.subheadline).foregroundColor(Theme.accent)
            HStack(spacing: 10) {
                Button { addNode(.storyboard) } label: {
                    Label("分镜脚本", systemImage: "list.bullet.rectangle")
                }
                Button { addNode(.audio) } label: { Label("音频", systemImage: "waveform") }
                Button { addNode(.subject) } label: {
                    Label("主体卡", systemImage: "person.crop.rectangle")
                }
            }
            .font(.subheadline).foregroundColor(Theme.accent)
        }
        .frame(width: size.width, height: size.height)
    }

    // MARK: Batch / multi-select bars

    /// 分组即工作流 run progress (waves by connection).
    @ViewBuilder
    private var workflowBar: some View {
        if let run = store.workflowRun, run.projectID == projectID,
           run.running || !run.message.isEmpty {
            HStack(spacing: 10) {
                if run.running {
                    ProgressView(
                        value: Double(run.done + run.failed),
                        total: Double(max(1, run.total)))
                        .frame(width: 80).tint(Theme.accent)
                } else {
                    Image(systemName: run.failed > 0
                          ? "exclamationmark.circle.fill"
                          : "checkmark.circle.fill")
                        .foregroundColor(run.failed > 0 ? .orange : .green)
                }
                Text(run.message)
                    .font(.subheadline).foregroundColor(.white)
                    .lineLimit(2)
                Spacer()
                if run.running {
                    Button("取消") { store.cancelWorkflowRun() }
                        .font(.subheadline).foregroundColor(Theme.accent)
                } else {
                    Button { store.workflowRun = nil } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .foregroundColor(Theme.muted)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(Theme.card).cornerRadius(14)
            .overlay(RoundedRectangle(cornerRadius: 14)
                .stroke(Theme.accent.opacity(0.5), lineWidth: 1))
        }
    }

    private func runWholeCanvas() {
        guard let project else { return }
        let ids = project.nodes.map { $0.id }
        guard project.nodes.contains(where: { $0.kind.isGeneratable })
        else {
            canvasNotice = "画布里还没有可生成的节点"
            return
        }
        let emptyCount = project.nodes.filter {
            $0.kind.isGeneratable
                && $0.prompt.trimmingCharacters(
                    in: .whitespacesAndNewlines).isEmpty
        }.count
        store.startWorkflowRun(projectID: projectID, nodeIDs: ids)
        canvasNotice = emptyCount > 0
            ? "工作流运行中；\(emptyCount) 个节点提示词为空会失败"
            : "工作流运行中：按连线分批生成，上游失败跳过下游"
    }

    private func runGroup(_ group: CanvasNode) {
        let members = (project?.nodes ?? [])
            .filter { $0.groupID == group.id }
        guard members.contains(where: { $0.kind.isGeneratable }) else {
            canvasNotice = "分组「\(group.title)」里没有可生成的节点"
            return
        }
        store.runGroup(projectID: projectID, groupID: group.id)
        canvasNotice = "运行分组「\(group.title)」：按连线分批生成"
    }

    @ViewBuilder
    private var batchBar: some View {
        if let summary = store.batchSummary, summary.total > 0,
           summary.projectID == projectID,
           summary.isActive || summary.failed > 0 || summary.cancelled > 0 {
            HStack(spacing: 10) {
                ProgressView(value: Double(summary.settled),
                             total: Double(max(1, summary.total)))
                    .frame(width: 90).tint(Theme.accent)
                Text(batchBarText(summary))
                    .font(.subheadline).foregroundColor(.white)
                    .lineLimit(2)
                Spacer()
                if summary.isActive {
                    Button("取消批量") { store.cancelBatch() }
                        .font(.subheadline).foregroundColor(Theme.accent)
                } else {
                    if summary.failed > 0 {
                        Button("重试失败") { store.retryFailedBatch() }
                            .font(.subheadline).fontWeight(.semibold)
                            .foregroundColor(Theme.accent)
                    }
                    Button { store.batchSummary = nil } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .foregroundColor(Theme.muted)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(Theme.card).cornerRadius(14)
            .overlay(RoundedRectangle(cornerRadius: 14)
                .stroke(Theme.cardBorder, lineWidth: 1))
        }
    }

    /// Counts must add up: done + failed + cancelled + running +
    /// queued == total, and every part the user caused is named.
    private func batchBarText(_ summary: BatchSummary) -> String {
        var parts = ["批量 \(summary.done)/\(summary.total)"]
        if summary.running > 0 { parts.append("生成中 \(summary.running)") }
        if summary.queued > 0 { parts.append("排队 \(summary.queued)") }
        if summary.failed > 0 { parts.append("失败 \(summary.failed)") }
        if summary.cancelled > 0 { parts.append("已取消 \(summary.cancelled)") }
        if summary.isActive && summary.cancelled > 0 {
            parts.append("运行中的会跑完")
        }
        return parts.joined(separator: " · ")
    }

    private var multiSelectBar: some View {
        let selected = (project?.nodes ?? []).filter { selectedIDs.contains($0.id) }
        let images = selected.filter { $0.kind == .image }.map { $0.id }
        let videos = selected.filter { $0.kind == .video }.map { $0.id }
        let audios = selected.filter { $0.kind == .audio }.map { $0.id }
        let groupable = selected.filter { $0.kind != .group }
        let expanded = project.map {
            store.expandedMemberIDs(project: $0, nodeIDs: selectedIDs)
        } ?? selectedIDs
        let hasGeneratable = (project?.nodes ?? []).contains {
            expanded.contains($0.id) && $0.kind.isGeneratable
        }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                Text("已选 \(selected.count)")
                    .font(.subheadline).fontWeight(.semibold)
                    .foregroundColor(.white)
                Button("运行工作流") {
                    store.startWorkflowRun(
                        projectID: projectID, nodeIDs: Array(expanded))
                    canvasNotice = "工作流运行中：按连线分批生成"
                    selectedIDs = []; multiSelect = false
                }
                .disabled(!hasGeneratable)
                Button("批量图片（\(images.count)）") { batchSelected(ids: images) }
                    .disabled(images.isEmpty)
                Button("批量视频（\(videos.count)）") { batchSelected(ids: videos) }
                    .disabled(videos.isEmpty)
                Button("批量音频（\(audios.count)）") { batchSelected(ids: audios) }
                    .disabled(audios.isEmpty)
                Button("打组") { makeGroup(members: groupable) }
                    .disabled(groupable.count < 2)
                Button("导出分组") { exportSelectedGroup() }
                    .disabled(groupable.isEmpty)
                Button("存为模板") {
                    templateSave = TemplateSaveRequest(
                        nodeIDs: selectedIDs, name: "我的工作流")
                }
                .disabled(groupable.isEmpty && selected.isEmpty)
                Button("删除", role: .destructive) {
                    pendingDeleteIDs = Set(selected.map { $0.id })
                }
                .disabled(selected.isEmpty)
                Button("取消") { selectedIDs = []; multiSelect = false }
            }
            .font(.subheadline).foregroundColor(Theme.accent)
            .padding(.horizontal, 14).padding(.vertical, 12)
        }
        .background(Theme.card).cornerRadius(14)
        .overlay(RoundedRectangle(cornerRadius: 14)
            .stroke(Theme.cardBorder, lineWidth: 1))
    }

    private func batchSelected(ids: [UUID]) {
        guard !ids.isEmpty, let project else { return }
        // Empty-prompt nodes are guaranteed failures; queueing them
        // inflates the batch total with work that cannot succeed.
        let eligible = ids.filter { id in
            guard let node = project.nodes.first(where: { $0.id == id })
            else { return false }
            return !node.prompt
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && node.status != .queued && node.status != .running
        }
        let skipped = ids.count - eligible.count
        if eligible.isEmpty {
            canvasNotice = "选中的节点提示词为空或正在生成，没有可批量生成的"
            return
        }
        store.batchGenerate(projectID: projectID, nodeIDs: eligible)
        canvasNotice = skipped > 0
            ? "已排队 \(eligible.count) 个，跳过 \(skipped) 个（提示词为空或生成中）"
            : "已排队 \(eligible.count) 个，并发上限 3"
        selectedIDs = []; multiSelect = false
    }

    private func makeGroup(members: [CanvasNode]) {
        guard members.count >= 2 else { return }
        let selectedGroups = (project?.nodes ?? []).filter {
            selectedIDs.contains($0.id) && $0.kind == .group
        }
        let stolen = members.filter { $0.groupID != nil }.count
        let minX = members.map { $0.x }.min() ?? 0
        let minY = members.map { $0.y }.min() ?? 0
        let maxX = (members.map { $0.x }.max() ?? 0) + Double(nodeW)
        let maxY = (members.map { $0.y }.max() ?? 0) + Double(nodeH)
        let groupCount = (project?.nodes.filter { $0.kind == .group }.count ?? 0) + 1
        let group = CanvasNode(
            kind: .group, title: "分组 \(groupCount)",
            x: minX - 24, y: minY - 64,
            groupW: max(300, maxX - minX + 48),
            groupH: max(220, maxY - minY + 88))
        let memberIDs = Set(members.map { $0.id })
        store.mutateProject(id: projectID) { p in
            p.nodes.insert(group, at: 0)
            for ni in p.nodes.indices where memberIDs.contains(p.nodes[ni].id) {
                p.nodes[ni].groupID = group.id
            }
        }
        selectedIDs = []; multiSelect = false
        if !selectedGroups.isEmpty {
            canvasNotice = "已打组 \(members.count) 个节点；选中的分组本身不能再打组，未包含"
        } else if stolen > 0 {
            canvasNotice = "已打组 \(members.count) 个节点，其中 \(stolen) 个已从原分组移入"
        }
    }

    private func exportSelectedGroup() {
        do {
            store.pendingShareURL = try store.exportGroupToFile(
                projectID: projectID, selectedIDs: selectedIDs)
        } catch {
            canvasNotice = "导出分组失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
        }
    }

    // MARK: Layers
    private func grid(size: CGSize) -> some View {
        Canvas { ctx, _ in
            let step: CGFloat = 44 * scale
            guard step > 8 else { return }
            let startX = offset.width.truncatingRemainder(dividingBy: step)
            let startY = offset.height.truncatingRemainder(dividingBy: step)
            var x = startX
            while x < size.width {
                var y = startY
                while y < size.height {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - 1.2, y: y - 1.2, width: 2.4, height: 2.4)),
                             with: .color(Color.white.opacity(0.13)))
                    y += step
                }
                x += step
            }
        }
        .allowsHitTesting(false)
    }

    private func point(_ node: CanvasNode, right: Bool) -> CGPoint {
        let size = nodeSize(node)
        return CGPoint(x: offset.width + (CGFloat(node.x) + (right ? size.width : 0)) * scale,
                       y: offset.height + (CGFloat(node.y) + size.height / 2) * scale)
    }

    private func connectionsLayer(_ project: Project, hidden: Set<UUID>) -> some View {
        Canvas { ctx, _ in
            for conn in project.connections {
                guard !hidden.contains(conn.from), !hidden.contains(conn.to),
                      let a = project.nodes.first(where: { $0.id == conn.from }),
                      let b = project.nodes.first(where: { $0.id == conn.to }) else { continue }
                let p1 = point(a, right: true), p2 = point(b, right: false)
                var path = Path()
                path.move(to: p1)
                let bend = max(40, abs(p2.x - p1.x) / 2)
                path.addCurve(to: p2,
                              control1: CGPoint(x: p1.x + bend, y: p1.y),
                              control2: CGPoint(x: p2.x - bend, y: p2.y))
                ctx.stroke(path, with: .color(Theme.accent.opacity(0.85)),
                           style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                ctx.fill(Path(ellipseIn: CGRect(x: p2.x - 4, y: p2.y - 4, width: 8, height: 8)),
                         with: .color(Theme.accent))
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: Group card

    private func groupCard(_ node: CanvasNode, project: Project) -> some View {
        let members = project.nodes.filter { $0.groupID == node.id }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                // Tap target is the title only, so the collapse
                // button beside it cannot also fire the tap.
                HStack(spacing: 6) {
                    Image(systemName: node.kind.icon).foregroundColor(Theme.accent)
                    Text(node.title).font(.subheadline).fontWeight(.semibold)
                        .foregroundColor(.white).lineLimit(1)
                    if node.locked {
                        Image(systemName: "lock.fill").font(.caption2)
                            .foregroundColor(Theme.accent)
                    }
                    Text("\(members.count) 个节点").font(.caption2)
                        .foregroundColor(Theme.muted)
                }
                .contentShape(Rectangle())
                .onTapGesture { handleTap(node) }
                Spacer()
                if multiSelect { selectionMark(node.id) }
                Button {
                    store.updateNode(projectID: projectID, nodeID: node.id) {
                        $0.collapsed.toggle()
                    }
                } label: {
                    Image(systemName: node.collapsed ? "chevron.down" : "chevron.up")
                        .font(.caption).fontWeight(.semibold)
                        .foregroundColor(Theme.accent)
                        .padding(6)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            // Only the header is the group's handle (desktop frame
            // behaviour). The frame body must not swallow touches:
            // panning the canvas from inside a group, or tapping a
            // member, was intercepted by the whole-frame drag/tap.
            .contentShape(Rectangle())
            .contextMenu { nodeMenu(node) }
            .highPriorityGesture(dragGesture(for: node, project: project))
            Spacer()
        }
        .background(Theme.accent.opacity(0.06))
        .cornerRadius(18)
        .overlay(RoundedRectangle(cornerRadius: 18)
            .stroke(selectedIDs.contains(node.id) ? Theme.accent
                        : Theme.accent.opacity(0.55),
                    style: StrokeStyle(lineWidth: selectedIDs.contains(node.id) ? 2.4 : 1.6,
                                       dash: [8, 6])))
        .allowsHitTesting(true)
    }

    private func selectionMark(_ id: UUID) -> some View {
        Image(systemName: selectedIDs.contains(id)
              ? "checkmark.circle.fill" : "circle")
            .foregroundColor(selectedIDs.contains(id) ? Theme.accent : Theme.muted)
    }

    // MARK: Node card

    private func nodeCard(_ node: CanvasNode, project: Project) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: node.kind.icon).foregroundColor(Theme.accent)
                Text(node.title).font(.subheadline).fontWeight(.semibold).lineLimit(1)
                if node.locked {
                    Image(systemName: "lock.fill").font(.caption2)
                        .foregroundColor(Theme.accent)
                }
                if node.favorite {
                    Image(systemName: "star.fill").font(.caption2)
                        .foregroundColor(.yellow)
                }
                Spacer()
                if multiSelect { selectionMark(node.id) }
                else if node.kind.isGeneratable {
                    StatusBadge(status: node.status, progress: node.progress)
                }
            }
            .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 8)
            ZStack {
                Rectangle().fill(Color.black.opacity(0.45))
                cardBody(node, project: project)
                if node.kind.isGeneratable,
                   node.status == .running || node.status == .queued {
                    Color.black.opacity(0.35)
                    VStack(spacing: 8) {
                        ProgressView().tint(.white)
                        Text(node.status == .queued ? "排队中"
                             : (node.progress > 0 ? "生成中 \(node.progress)%" : "生成中"))
                            .font(.caption).foregroundColor(.white)
                    }
                }
            }
            .frame(height: 148).clipped()
            .overlay(alignment: .topTrailing) {
                if node.allResultURLs.count > 1 {
                    Label("\(node.allResultURLs.count)",
                          systemImage: "photo.stack")
                        .font(.caption2).fontWeight(.semibold)
                        .foregroundColor(.white)
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(Color.black.opacity(0.6))
                        .cornerRadius(8)
                        .padding(8)
                }
            }
            HStack(spacing: 8) {
                Text(footerText(node, project: project))
                    .font(.caption2).foregroundColor(Theme.muted).lineLimit(1)
                Spacer()
                if node.kind.isGeneratable && !multiSelect {
                    Button {
                        requestGenerate(node)
                    } label: {
                        Label(node.status == .failed ? "重试"
                              : node.status == .queued ? "排队中"
                              : node.status == .running ? "生成中"
                              : node.hasResult ? "重新生成"
                              : (node.kind == .audio ? "生成配音" : "生成"),
                              systemImage: "wand.and.stars")
                            .font(.caption).fontWeight(.semibold)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Theme.accent).foregroundColor(.white).cornerRadius(9)
                    }
                    // A queued batch node is not in generatingNodeIDs
                    // yet; tapping 生成 used to start it immediately,
                    // bypassing the batch concurrency limit.
                    .disabled(store.generatingNodeIDs.contains(node.id)
                              || node.status == .queued
                              || node.status == .running)
                    .opacity(node.status == .queued
                             || node.status == .running ? 0.55 : 1)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            if let err = node.errorMessage, node.status == .failed {
                Text(err).font(.caption2).foregroundColor(.red)
                    .lineLimit(2).padding(.horizontal, 12).padding(.bottom, 8)
            }
        }
        .background(Theme.card)
        .cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16)
            .stroke(connectFromID == node.id || selectedIDs.contains(node.id)
                        ? Theme.accent : Theme.cardBorder,
                    lineWidth: connectFromID == node.id
                        || selectedIDs.contains(node.id) ? 2 : 1))
        .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
        .onTapGesture { handleTap(node) }
        .contextMenu { nodeMenu(node) }
        // 必须用 global 坐标系：local 坐标系随节点移动，translation 会反馈放大导致乱跳。
        // highPriority 保证拖节点时画布平移不跟着动。
        .highPriorityGesture(dragGesture(for: node, project: project))
    }

    @ViewBuilder
    private func cardBody(_ node: CanvasNode, project: Project) -> some View {
        switch node.kind {
        case .image:
            if let url = node.resultDisplayURL(refsDir: store.refsDir) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                    else if phase.error != nil {
                        VStack(spacing: 4) {
                            Image(systemName: "photo.badge.exclamationmark")
                                .foregroundColor(Theme.muted)
                            Text("图片加载失败").font(.caption2)
                                .foregroundColor(Theme.muted)
                        }
                    } else { ProgressView() }
                }
            } else {
                promptPreview(node, placeholder: "点开编辑提示词")
            }
        case .video:
            if node.hasResult {
                // 卡片内不放播放器（会抢走点按/拖动）；点开节点在编辑页播放
                VStack(spacing: 6) {
                    Image(systemName: "play.circle.fill").font(.largeTitle)
                        .foregroundColor(Theme.accent)
                    Text("视频已生成，点开播放").font(.caption).foregroundColor(Theme.muted)
                }
            } else {
                promptPreview(node, placeholder: "点开编辑提示词")
            }
        case .storyboard:
            if node.shots.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: node.kind.icon).font(.title2)
                        .foregroundColor(Theme.muted)
                    Text(node.scriptText.isEmpty
                         ? "点开导入剧本，AI 拆镜" : "剧本已导入，点开 AI 拆镜")
                        .font(.caption).foregroundColor(Theme.muted)
                        .multilineTextAlignment(.center).padding(.horizontal, 10)
                }
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(node.shots.prefix(4))) { shot in
                        HStack(spacing: 5) {
                            Text("\(shot.no)").font(.caption2).fontWeight(.bold)
                                .foregroundColor(Theme.accent)
                            Text(shot.visual.isEmpty ? "（未写画面）" : shot.visual)
                                .font(.caption).foregroundColor(.white.opacity(0.85))
                                .lineLimit(1)
                            Spacer()
                            if shot.status == "done" {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.caption2).foregroundColor(.green)
                            }
                        }
                    }
                    if node.shots.count > 4 {
                        Text("…共 \(node.shots.count) 镜")
                            .font(.caption2).foregroundColor(Theme.muted)
                    }
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.top, 10)
            }
        case .audio:
            VStack(spacing: 6) {
                Image(systemName: "waveform").font(.title2)
                    .foregroundColor(node.audioFile != nil ? Theme.accent : Theme.muted)
                Text(node.prompt.isEmpty ? "点开写台词生成配音" : node.prompt)
                    .font(.caption).foregroundColor(Theme.muted)
                    .lineLimit(4).multilineTextAlignment(.center)
                    .padding(.horizontal, 10)
                if node.audioFile != nil {
                    Text("已有配音，点开播放").font(.caption2)
                        .foregroundColor(Theme.accent)
                }
            }
        case .subject:
            subjectCardBody(node, project: project)
        case .markdown:
            if node.prompt.isEmpty {
                promptPreview(node, placeholder: "点开写 Markdown")
            } else {
                Text(ScriptImport.plainText(fromMarkdown: node.prompt))
                    .font(.caption).foregroundColor(.white.opacity(0.85))
                    .lineLimit(7)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: .topLeading)
                    .padding(12)
            }
        case .director:
            directorCardBody(node)
        case .text, .group:
            promptPreview(node, placeholder: "点开编辑内容")
        }
    }

    @ViewBuilder
    private func subjectCardBody(_ node: CanvasNode, project: Project) -> some View {
        if let sid = node.subjectID,
           let card = project.subjects.first(where: { $0.id == sid }) {
            VStack(spacing: 6) {
                Image(systemName: node.kind.icon).font(.title2)
                    .foregroundColor(Theme.accent)
                Text("@\(card.name) · \(card.kind)")
                    .font(.caption).fontWeight(.semibold).foregroundColor(.white)
                Text(card.desc.isEmpty ? "点开写主体设定" : card.desc)
                    .font(.caption).foregroundColor(Theme.muted)
                    .lineLimit(3).multilineTextAlignment(.center)
                    .padding(.horizontal, 10)
                Text("参考图 \(card.refFiles.count) 张 · v\(card.version)\(card.locked ? " · 已锁定" : "")")
                    .font(.caption2).foregroundColor(Theme.muted)
            }
        } else {
            promptPreview(node, placeholder: "未关联主体卡，点开关联")
        }
    }

    @ViewBuilder
    private func directorCardBody(_ node: CanvasNode) -> some View {
        let scene = DirectorScene.from(json: node.directorJSON)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "cube.transparent")
                    .foregroundColor(Theme.accent)
                Text(scene.template + "片场")
                    .font(.caption).fontWeight(.semibold)
                    .foregroundColor(.white)
            }
            Text(scene.characters.isEmpty
                 ? "还没有角色"
                 : scene.characters.map { $0.name }
                     .joined(separator: "、"))
                .font(.caption).foregroundColor(Theme.muted)
                .lineLimit(2)
            Text(scene.cameras.map { $0.shotType }
                .joined(separator: " / ") + " 机位")
                .font(.caption2).foregroundColor(Theme.muted)
            Text("点开摆站位、调机位、导出首帧")
                .font(.caption2).foregroundColor(Theme.accent)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity,
               alignment: .topLeading)
        .padding(.top, 10)
    }

    private func promptPreview(_ node: CanvasNode, placeholder: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: node.kind.icon).font(.title2).foregroundColor(Theme.muted)
            Text(node.prompt.isEmpty ? placeholder : node.prompt)
                .font(.caption).foregroundColor(Theme.muted)
                .lineLimit(5).multilineTextAlignment(.center).padding(.horizontal, 10)
        }
    }

    /// Desktop shows a 费用预估徽标 on the node; the card footer is
    /// the phone equivalent. Unpriced says so instead of hiding it.
    private func feeShort(_ node: CanvasNode) -> String {
        let est = Pricing.estimate(
            images: node.kind == .image ? max(1, node.count) : 0,
            videos: node.kind == .video ? 1 : 0,
            avgSeconds: node.duration, channel: store.activeChannel)
        if let amount = est.amount {
            return "预计 \(Pricing.formatMoney(amount, currency: est.currency))"
        }
        return "未设单价"
    }

    private func footerText(_ node: CanvasNode, project: Project) -> String {
        switch node.kind {
        case .video:
            var parts = ["\(node.aspectRatio)", "\(node.duration)秒", feeShort(node)]
            if !node.cameraMove.isEmpty { parts.append(node.cameraMove) }
            if node.referenceMode != "reference" {
                parts.append(ParamCompat.referenceModeLabel(node.referenceMode))
            }
            return parts.joined(separator: " · ")
        case .image:
            var parts = [node.aspectRatio, node.imageSize]
            if node.count > 1 { parts.append("×\(node.count)") }
            parts.append(feeShort(node))
            return parts.joined(separator: " · ")
        case .storyboard:
            return node.shots.isEmpty ? "分镜脚本"
                : "\(node.shots.count) 镜 · 共 \(ShotOps.totalDuration(node.shots)) 秒"
        case .audio: return "\(node.voice) · \(node.emotion) · \(String(format: "%.1fx", node.speed))"
        case .subject:
            if let sid = node.subjectID,
               let card = project.subjects.first(where: { $0.id == sid }) {
                return "\(card.kind)主体 · @\(card.name)"
            }
            return "主体卡"
        case .markdown: return "Markdown · \(node.prompt.count) 字"
        case .text: return "文字"
        case .group: return "分组"
        case .director:
            return DirectorScene.from(json: node.directorJSON).summary
        }
    }

    // MARK: Tap / menu / drag

    private func handleTap(_ node: CanvasNode) {
        if multiSelect {
            if selectedIDs.contains(node.id) { selectedIDs.remove(node.id) }
            else { selectedIDs.insert(node.id) }
            return
        }
        if let from = connectFromID {
            if from == node.id {
                // Tapping the source again cancels; it used to open
                // the editor with connect mode still armed behind it.
                connectFromID = nil
                return
            }
            guard let project,
                  let source = project.nodes.first(where: { $0.id == from })
            else { connectFromID = nil; return }
            if source.kind == .group || node.kind == .group {
                canvasNotice = "分组是容器，不能连线；连分组里的成员节点"
                return
            }
            if project.connections.contains(where: {
                $0.from == from && $0.to == node.id
            }) {
                canvasNotice = "这两个节点已经连过了"
                connectFromID = nil
                return
            }
            if project.connections.contains(where: {
                $0.from == node.id && $0.to == from
            }) {
                canvasNotice = "反向已经有一条连线，再连会成环"
                connectFromID = nil
                return
            }
            store.mutateProject(id: projectID) { p in
                p.connections.append(Connection(from: from, to: node.id))
            }
            connectFromID = nil
            canvasNotice = "已连线「\(source.title)」→「\(node.title)」"
        } else {
            editingNodeID = node.id
        }
    }

    @ViewBuilder
    /// Single-node generate entry: an uncertain failed submit may
    /// already be charged, so retry goes through a billing confirm
    /// instead of resubmitting on a bare tap.
    private func requestGenerate(_ node: CanvasNode) {
        if node.status == .failed,
           PollLogic.isUncertain(errorMessage: node.errorMessage) {
            uncertainRetryNodeID = node.id
        } else {
            store.generate(projectID: projectID, nodeID: node.id)
        }
    }

    private func nodeMenu(_ node: CanvasNode) -> some View {
        Button { editingNodeID = node.id } label: {
            Label("编辑", systemImage: "pencil")
        }
        if node.kind.isGeneratable {
            Button { requestGenerate(node) } label: {
                Label(node.status == .failed ? "重试"
                      : node.hasResult ? "重新生成"
                      : (node.kind == .audio ? "生成配音" : "生成"),
                      systemImage: "wand.and.stars")
            }
            .disabled(node.status == .queued || node.status == .running
                      || store.generatingNodeIDs.contains(node.id))
        }
        if let url = node.resultDisplayURL(refsDir: store.refsDir) {
            ShareLink(item: url) {
                Label(url.isFileURL ? "下载 / 分享结果" : "分享结果链接",
                      systemImage: "square.and.arrow.down")
            }
        }
        if node.kind == .image || node.kind == .video {
            Button {
                let variant = NodeOps.variant(node)
                store.mutateProject(id: projectID) { $0.nodes.append(variant) }
                canvasNotice = "已建参数变体（种子 \(variant.seed ?? 0)），点生成出图"
            } label: {
                Label("参数变体（换种子）", systemImage: "shuffle")
            }
        }
        if node.kind == .subject, let sid = node.subjectID,
           let card = project?.subjects.first(where: { $0.id == sid }) {
            Button {
                UIPasteboard.general.string = "@\(card.name) "
                canvasNotice = "已复制 @\(card.name)，粘到提示词里引用"
            } label: {
                Label("复制 @引用", systemImage: "at")
            }
        }
        if node.kind == .image || node.kind == .video {
            Button { mediaToolsNodeID = node.id } label: {
                Label("媒体工具", systemImage: "wand.and.rays")
            }
        }
        Button {
            store.updateNode(projectID: projectID, nodeID: node.id) {
                $0.locked.toggle()
            }
            canvasNotice = node.locked
                ? "已解锁「\(node.title)」，可以拖动和改标题了"
                : "已锁定「\(node.title)」位置，拖动和改标题先解锁"
        } label: {
            Label(node.locked ? "解锁位置" : "锁定位置",
                  systemImage: node.locked ? "lock.open" : "lock")
        }
        Button {
            store.updateNode(projectID: projectID, nodeID: node.id) {
                $0.favorite.toggle()
            }
        } label: {
            Label(node.favorite ? "取消收藏" : "收藏",
                  systemImage: node.favorite ? "star.fill" : "star")
        }
        if node.kind == .image && node.hasResult {
            Button {
                Task {
                    if let card = await store.saveNodeAsSubject(
                        projectID: projectID, nodeID: node.id) {
                        canvasNotice = "已存为主体卡 @\(card.name)"
                    } else {
                        canvasNotice = "存主体卡失败：节点没有可用图片"
                    }
                }
            } label: {
                Label("存为主体卡", systemImage: "person.crop.rectangle")
            }
        }
        if node.kind == .group {
            Button { runGroup(node) } label: {
                Label("运行分组（工作流）", systemImage: "play.circle")
            }
            Button {
                templateSave = TemplateSaveRequest(
                    nodeIDs: [node.id], name: node.title)
            } label: {
                Label("存为工作流模板", systemImage: "square.stack.3d.up")
            }
            Button {
                do {
                    store.pendingShareURL = try store.exportGroupToFile(
                        projectID: projectID, groupID: node.id)
                } catch {
                    canvasNotice = "导出分组失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
                }
            } label: {
                Label("导出分组 .beeftv-group.json",
                      systemImage: "square.and.arrow.up")
            }
        }
        if node.kind == .group {
            Button {
                store.updateNode(projectID: projectID, nodeID: node.id) {
                    $0.collapsed.toggle()
                }
            } label: {
                Label(node.collapsed ? "展开分组" : "折叠分组",
                      systemImage: node.collapsed ? "chevron.down" : "chevron.up")
            }
        } else {
            Button { duplicateNode(node) } label: {
                Label("复制", systemImage: "doc.on.doc")
            }
        }
        if [.video, .image, .audio, .storyboard, .text, .markdown]
            .contains(node.kind) {
            Button {
                if store.addNodeToTimeline(projectID: projectID, nodeID: node.id) {
                    showTimeline = true
                } else {
                    canvasNotice = node.hasResult || node.kind == .storyboard
                        ? "没能加入时间线（可能还没有可用的结果）"
                        : "先生成结果，再加入时间线"
                }
            } label: {
                Label("加入时间线", systemImage: "timeline.selection")
            }
        }
        if node.kind != .group {
            Button { connectFromID = node.id } label: {
                Label("连线到…", systemImage: "point.topleft.down.curvedto.point.bottomright.up")
            }
        }
        Button(role: .destructive) {
            pendingDeleteIDs = [node.id]
        } label: {
            Label(node.kind == .group ? "删除分组（保留成员）" : "删除",
                  systemImage: "trash")
        }
    }

    private func duplicateNode(_ node: CanvasNode) {
        let copy = NodeOps.duplicate(node)
        store.mutateProject(id: projectID) { $0.nodes.append(copy) }
        canvasNotice = "已复制「\(node.title)」"
    }

    private func dragGesture(for node: CanvasNode, project: Project) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { value in
                // Two-finger pinch also produces drag translations;
                // the node must not chase the pinch.
                if pinchActive { return }
                // 锁定位置: a locked node cannot be dragged (desktop
                // lock position/size). Unlock via long-press menu.
                if node.locked { return }
                if dragStart[node.id] == nil {
                    // Who moves with this drag: a group carries its
                    // whole subtree; in multi-select, dragging a
                    // selected node moves the whole selection (and
                    // any selected group's subtree).
                    var moving: Set<UUID> = [node.id]
                    if node.kind == .group {
                        moving.formUnion(GroupLogic.descendantIDs(
                            of: node.id,
                            nodes: project.nodes.map { ($0.id, $0.groupID) }))
                    }
                    if multiSelect && selectedIDs.contains(node.id) {
                        moving.formUnion(selectedIDs)
                        for id in selectedIDs {
                            moving.formUnion(GroupLogic.descendantIDs(
                                of: id,
                                nodes: project.nodes.map { ($0.id, $0.groupID) }))
                        }
                    }
                    for member in project.nodes
                    where moving.contains(member.id) && !member.locked {
                        dragStart[member.id] = CGPoint(x: member.x, y: member.y)
                    }
                }
                guard let start = dragStart[node.id] else { return }
                let pos = CanvasMath.draggedPosition(
                    start: start, translation: value.translation, scale: Double(scale))
                let dx = Double(pos.x - start.x), dy = Double(pos.y - start.y)
                let starts = dragStart
                store.mutateProject(id: projectID) { p in
                    for ni in p.nodes.indices {
                        guard let s = starts[p.nodes[ni].id] else { continue }
                        p.nodes[ni].x = Double(s.x) + dx
                        p.nodes[ni].y = Double(s.y) + dy
                    }
                }
            }
            .onEnded { _ in
                dragStart = [:]
                // Membership follows the drop only for nodes the user
                // dragged directly. Members carried by their group
                // keep membership even if the frame now overlaps
                // another group.
                var direct: Set<UUID> = []
                if node.kind != .group { direct.insert(node.id) }
                if multiSelect && selectedIDs.contains(node.id) {
                    direct.formUnion(selectedIDs)
                }
                for id in direct {
                    if let moved = project.nodes.first(where: { $0.id == id }),
                       moved.kind != .group {
                        updateGroupMembership(nodeID: id)
                    }
                }
            }
    }

    /// Dropping a node whose center lands inside a group frame joins
    /// that group; dropping it outside every frame leaves its group.
    private func updateGroupMembership(nodeID: UUID) {
        guard let project,
              let node = project.nodes.first(where: { $0.id == nodeID }),
              node.kind != .group else { return }
        let target = project.nodes
            .filter { $0.kind == .group }
            .last(where: { group in
                // Expanded size even when collapsed: dropping onto a
                // collapsed frame joins it (its display height is
                // just the header, the frame still owns that area).
                GroupLogic.containsCenter(
                    groupX: group.x, groupY: group.y,
                    groupW: max(240, group.groupW),
                    groupH: max(160, group.groupH),
                    nodeX: node.x, nodeY: node.y,
                    nodeW: Double(nodeW), nodeH: Double(nodeH))
            })
        if node.groupID != target?.id {
            store.updateNode(projectID: projectID, nodeID: nodeID) {
                $0.groupID = target?.id
            }
        }
    }

    // MARK: Gestures / layout
    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { value in
                if pinchActive { return }
                if panStart == nil { panStart = offset }
                guard let start = panStart else { return }
                offset = CGSize(width: start.width + value.translation.width,
                                height: start.height + value.translation.height)
            }
            .onEnded { _ in panStart = nil; lastOffset = offset }
    }
    private var zoomGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                pinchActive = true
                if zoomStart == nil { zoomStart = (scale, offset) }
                guard let start = zoomStart else { return }
                let cam = CanvasMath.zoomedCamera(
                    startScale: Double(start.scale), startOffset: start.offset,
                    magnification: Double(value), viewport: viewportSize)
                scale = CGFloat(cam.scale); offset = cam.offset
            }
            .onEnded { _ in
                zoomStart = nil; lastScale = scale; lastOffset = offset
                pinchActive = false
                dragStart = [:]; panStart = nil
            }
    }

    private func addNode(_ kind: NodeKind) {
        // 新节点落在当前镜头中心附近的空位，建完就能看见，也不叠在
        // 已有节点上（旧的按计数 cascade 删过节点后会重用同一位置）。
        let size = kind == .group ? CGSize(width: 520, height: 420)
                                  : CGSize(width: nodeW, height: nodeH)
        let center = CGPoint(
            x: (viewportSize.width / 2 - offset.width) / scale,
            y: (viewportSize.height / 2 - offset.height) / scale)
        let existing = (project?.nodes ?? []).map { node -> CGRect in
            let s = nodeSize(node)
            return CGRect(x: node.x, y: node.y,
                          width: Double(s.width), height: Double(s.height))
        }
        let spawn = CanvasMath.freeSpawnPosition(
            center: center, size: size, existing: existing)
        let cx = Double(spawn.x - size.width / 2)
        let cy = Double(spawn.y - size.height / 2)
        let title: String
        switch kind {
        case .storyboard: title = "分镜脚本"
        case .director: title = "导演台"
        case .group: title = "新分组"
        case .subject: title = SubjectRef.uniqueName(
            base: "新主体",
            existing: (project?.subjects ?? []).map { $0.name })
        default: title = "新\(kind.label)节点"
        }
        var node = CanvasNode(kind: kind, title: title, x: cx, y: cy,
                              aspectRatio: project?.aspectRatio ?? store.composerAspect)
        if kind == .director {
            let scene = DirectorScene.make(template: "客厅",
                                           characterNames: [])
            node.directorJSON = scene.jsonString()
            node.prompt = DirectorExport.shotListText(scene: scene)
        }
        if kind == .subject {
            // 主体节点背后必须有一张主体卡，建节点时一起建。名字唯一，
            // 否则 @新主体 注入时只能命中第一张卡。
            let card = SubjectCard(name: title, kind: "角色", desc: "")
            node.subjectID = card.id
            store.mutateProject(id: projectID) { p in
                p.subjects.append(card)
                p.nodes.append(node)
            }
        } else {
            store.mutateProject(id: projectID) { $0.nodes.append(node) }
        }
        connectFromID = nil
        editingNodeID = node.id
    }

    /// 助手建完分镜后把镜头对准新节点（切 Tab 回来 onAppear 也补一次）
    @discardableResult
    private func applyPendingFocus(size: CGSize) -> Bool {
        guard store.canvasFocusToken != handledFocusToken, let project else { return false }
        handledFocusToken = store.canvasFocusToken
        let targets = project.nodes.filter { store.canvasFocusIDs.contains($0.id) }
        guard !targets.isEmpty else { return false }
        fittedProjectID = project.id
        fitTo(nodes: targets, size: size)
        return true
    }
    /// 若当前镜头里一个节点都看不到，强制重新对准全部节点。
    private func ensureNodesVisible(size: CGSize) {
        guard let project, !project.nodes.isEmpty, size.width > 10, size.height > 10 else { return }
        let visible = CanvasMath.anyRectVisible(
            rects: visibleRects(project),
            offset: offset, scale: Double(scale), viewport: size)
        if !visible { fit(size: size) }
    }
    private func fitTo(nodes: [CanvasNode], size: CGSize) {
        let cam = CanvasMath.focusTransform(
            rects: nodes.map { node in
                let s = nodeSize(node)
                return CGRect(x: node.x, y: node.y,
                              width: Double(s.width), height: Double(s.height))
            }, viewport: size)
        scale = CGFloat(cam.scale); lastScale = scale
        offset = cam.offset; lastOffset = offset
    }
    private func fit(size: CGSize) {
        guard size.width > 10, size.height > 10 else { return }
        fittedProjectID = projectID
        guard let project, !project.nodes.isEmpty else {
            scale = 0.62; lastScale = scale
            offset = CGSize(width: 20, height: 20); lastOffset = offset
            return
        }
        let cam = CanvasMath.fitTransform(
            rects: visibleRects(project), viewport: size)
        scale = CGFloat(cam.scale); lastScale = scale
        offset = cam.offset; lastOffset = offset
    }
}
