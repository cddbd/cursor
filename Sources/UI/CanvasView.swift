import SwiftUI
import PhotosUI
import AVKit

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

    var body: some View {
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    Theme.bg.ignoresSafeArea()
                        .contentShape(Rectangle())
                        .gesture(panGesture)
                        .simultaneousGesture(zoomGesture)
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
                    if connectFromID != nil {
                        HStack {
                            Image(systemName: "point.topleft.down.curvedto.point.bottomright.up")
                            Text("点另一个节点完成连线").font(.subheadline)
                            Spacer()
                            Button("取消") { connectFromID = nil }
                        }
                        .padding(12).background(Theme.accent).foregroundColor(.white)
                        .cornerRadius(14).padding(14)
                    }
                }
                .overlay(alignment: .bottom) {
                    VStack(spacing: 10) {
                        batchBar
                        if multiSelect { multiSelectBar }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, multiSelect ? 18 : 28)
                }
                .overlay(alignment: .bottomTrailing) {
                    if let project, !project.nodes.isEmpty, !multiSelect,
                       store.batchSummary?.isActive != true {
                        Button { fit(size: viewportSize) } label: {
                            Label("回到节点", systemImage: "scope")
                                .font(.subheadline).fontWeight(.semibold)
                                .padding(.horizontal, 14).padding(.vertical, 10)
                                .background(Theme.card).foregroundColor(Theme.accent)
                                .cornerRadius(13)
                                .overlay(RoundedRectangle(cornerRadius: 13)
                                    .stroke(Theme.cardBorder, lineWidth: 1))
                        }
                        .padding(.trailing, 16).padding(.bottom, 28)
                    }
                }
                .onAppear {
                    viewportSize = geo.size
                    store.currentProjectID = projectID
                    // 镜头保证：每次打开画布都对准节点，绝不出现空白画布
                    if !applyPendingFocus(size: geo.size) {
                        fit(size: geo.size)
                    }
                    ensureNodesVisible(size: geo.size)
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

    @ViewBuilder
    private var batchBar: some View {
        if let summary = store.batchSummary, summary.total > 0,
           summary.projectID == projectID,
           summary.isActive || summary.failed > 0 {
            HStack(spacing: 10) {
                ProgressView(value: Double(summary.done + summary.failed),
                             total: Double(max(1, summary.total)))
                    .frame(width: 90).tint(Theme.accent)
                Text(summary.failed > 0
                     ? "批量 \(summary.done)/\(summary.total) · 失败 \(summary.failed)"
                     : "批量生成 \(summary.done)/\(summary.total)")
                    .font(.subheadline).foregroundColor(.white)
                Spacer()
                if summary.isActive {
                    Button("取消批量") { store.cancelBatch() }
                        .font(.subheadline).foregroundColor(Theme.accent)
                } else if summary.failed > 0 {
                    Button("重试失败") { store.retryFailedBatch() }
                        .font(.subheadline).fontWeight(.semibold)
                        .foregroundColor(Theme.accent)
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

    private var multiSelectBar: some View {
        let selected = (project?.nodes ?? []).filter { selectedIDs.contains($0.id) }
        let images = selected.filter { $0.kind == .image }.map { $0.id }
        let videos = selected.filter { $0.kind == .video }.map { $0.id }
        let groupable = selected.filter { $0.kind != .group }
        return HStack(spacing: 12) {
            Text("已选 \(selectedIDs.count)")
                .font(.subheadline).fontWeight(.semibold).foregroundColor(.white)
            Spacer()
            Button("批量图片") { batchSelected(ids: images) }
                .disabled(images.isEmpty)
            Button("批量视频") { batchSelected(ids: videos) }
                .disabled(videos.isEmpty)
            Button("打组") { makeGroup(members: groupable) }
                .disabled(groupable.count < 2)
            Button("删除", role: .destructive) {
                store.deleteNodes(projectID: projectID, ids: selectedIDs)
                selectedIDs = []; multiSelect = false
            }
            .disabled(selectedIDs.isEmpty)
            Button("取消") { selectedIDs = []; multiSelect = false }
        }
        .font(.subheadline).foregroundColor(Theme.accent)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Theme.card).cornerRadius(14)
        .overlay(RoundedRectangle(cornerRadius: 14)
            .stroke(Theme.cardBorder, lineWidth: 1))
    }

    private func batchSelected(ids: [UUID]) {
        guard !ids.isEmpty else { return }
        store.batchGenerate(projectID: projectID, nodeIDs: ids)
        selectedIDs = []; multiSelect = false
    }

    private func makeGroup(members: [CanvasNode]) {
        guard members.count >= 2 else { return }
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
                Image(systemName: node.kind.icon).foregroundColor(Theme.accent)
                Text(node.title).font(.subheadline).fontWeight(.semibold)
                    .foregroundColor(.white).lineLimit(1)
                Text("\(members.count) 个节点").font(.caption2)
                    .foregroundColor(Theme.muted)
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
            Spacer()
        }
        .background(Theme.accent.opacity(0.06))
        .cornerRadius(18)
        .overlay(RoundedRectangle(cornerRadius: 18)
            .stroke(selectedIDs.contains(node.id) ? Theme.accent
                        : Theme.accent.opacity(0.55),
                    style: StrokeStyle(lineWidth: selectedIDs.contains(node.id) ? 2.4 : 1.6,
                                       dash: [8, 6])))
        .contentShape(Rectangle())
        .onTapGesture { handleTap(node) }
        .contextMenu { nodeMenu(node) }
        .highPriorityGesture(dragGesture(for: node, project: project))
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
                        Text(node.progress > 0 ? "生成中 \(node.progress)%" : node.status.label)
                            .font(.caption).foregroundColor(.white)
                    }
                }
            }
            .frame(height: 148).clipped()
            HStack(spacing: 8) {
                Text(footerText(node, project: project))
                    .font(.caption2).foregroundColor(Theme.muted).lineLimit(1)
                Spacer()
                if node.kind.isGeneratable && !multiSelect {
                    Button {
                        store.generate(projectID: projectID, nodeID: node.id)
                    } label: {
                        Label(node.status == .failed ? "重试"
                              : (node.kind == .audio ? "生成配音" : "生成"),
                              systemImage: "wand.and.stars")
                            .font(.caption).fontWeight(.semibold)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Theme.accent).foregroundColor(.white).cornerRadius(9)
                    }
                    .disabled(store.generatingNodeIDs.contains(node.id))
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
            if let urlStr = node.resultURL, let url = URL(string: urlStr) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                    else { ProgressView() }
                }
            } else {
                promptPreview(node, placeholder: "点开编辑提示词")
            }
        case .video:
            if node.resultURL != nil {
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

    private func promptPreview(_ node: CanvasNode, placeholder: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: node.kind.icon).font(.title2).foregroundColor(Theme.muted)
            Text(node.prompt.isEmpty ? placeholder : node.prompt)
                .font(.caption).foregroundColor(Theme.muted)
                .lineLimit(5).multilineTextAlignment(.center).padding(.horizontal, 10)
        }
    }

    private func footerText(_ node: CanvasNode, project: Project) -> String {
        switch node.kind {
        case .video: return "\(node.aspectRatio) · \(node.duration)秒"
        case .image: return node.aspectRatio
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
        }
    }

    // MARK: Tap / menu / drag

    private func handleTap(_ node: CanvasNode) {
        if multiSelect {
            if selectedIDs.contains(node.id) { selectedIDs.remove(node.id) }
            else { selectedIDs.insert(node.id) }
            return
        }
        if let from = connectFromID, from != node.id {
            store.mutateProject(id: projectID) { p in
                if !p.connections.contains(where: { $0.from == from && $0.to == node.id }) {
                    p.connections.append(Connection(from: from, to: node.id))
                }
            }
            connectFromID = nil
        } else {
            editingNodeID = node.id
        }
    }

    @ViewBuilder
    private func nodeMenu(_ node: CanvasNode) -> some View {
        Button { editingNodeID = node.id } label: {
            Label("编辑", systemImage: "pencil")
        }
        if node.kind.isGeneratable {
            Button { store.generate(projectID: projectID, nodeID: node.id) } label: {
                Label(node.kind == .audio ? "生成配音" : "生成",
                      systemImage: "wand.and.stars")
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
                store.addNodeToTimeline(projectID: projectID, nodeID: node.id)
                showTimeline = true
            } label: {
                Label("加入时间线", systemImage: "timeline.selection")
            }
        }
        Button { connectFromID = node.id } label: {
            Label("连线到…", systemImage: "point.topleft.down.curvedto.point.bottomright.up")
        }
        Button(role: .destructive) {
            store.deleteNodes(projectID: projectID, ids: [node.id])
            selectedIDs.remove(node.id)
        } label: {
            Label(node.kind == .group ? "删除分组（保留成员）" : "删除",
                  systemImage: "trash")
        }
    }

    private func duplicateNode(_ node: CanvasNode) {
        var copy = node
        copy.id = UUID()
        copy.title = node.title + " 副本"
        copy.x += 36; copy.y += 36
        copy.groupID = nil
        copy.createdAt = Date()
        if copy.status == .running || copy.status == .queued { copy.status = .idle }
        copy.shots = node.shots.map { shot in
            var m = shot
            m.id = UUID(); m.imageNodeID = nil; m.videoNodeID = nil
            m.status = "idle"
            return m
        }
        store.mutateProject(id: projectID) { $0.nodes.append(copy) }
    }

    private func dragGesture(for node: CanvasNode, project: Project) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { value in
                if dragStart[node.id] == nil {
                    dragStart[node.id] = CGPoint(x: node.x, y: node.y)
                    // Dragging a group carries its members along.
                    if node.kind == .group {
                        for member in project.nodes where member.groupID == node.id {
                            dragStart[member.id] = CGPoint(x: member.x, y: member.y)
                        }
                    }
                }
                guard let start = dragStart[node.id] else { return }
                let pos = CanvasMath.draggedPosition(
                    start: start, translation: value.translation, scale: Double(scale))
                if node.kind == .group {
                    let dx = Double(pos.x - start.x), dy = Double(pos.y - start.y)
                    let starts = dragStart
                    store.mutateProject(id: projectID) { p in
                        for ni in p.nodes.indices {
                            guard let s = starts[p.nodes[ni].id] else { continue }
                            p.nodes[ni].x = Double(s.x) + dx
                            p.nodes[ni].y = Double(s.y) + dy
                        }
                    }
                } else {
                    store.updateNode(projectID: projectID, nodeID: node.id) {
                        $0.x = Double(pos.x); $0.y = Double(pos.y)
                    }
                }
            }
            .onEnded { _ in
                let wasGroup = node.kind == .group
                if wasGroup {
                    dragStart = [:]
                } else {
                    dragStart[node.id] = nil
                    updateGroupMembership(nodeID: node.id)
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
                GroupLogic.containsCenter(
                    groupX: group.x, groupY: group.y,
                    groupW: Double(nodeSize(group).width),
                    groupH: Double(nodeSize(group).height),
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
                if zoomStart == nil { zoomStart = (scale, offset) }
                guard let start = zoomStart else { return }
                let cam = CanvasMath.zoomedCamera(
                    startScale: Double(start.scale), startOffset: start.offset,
                    magnification: Double(value), viewport: viewportSize)
                scale = CGFloat(cam.scale); offset = cam.offset
            }
            .onEnded { _ in
                zoomStart = nil; lastScale = scale; lastOffset = offset
            }
    }

    private func addNode(_ kind: NodeKind) {
        // 新节点落在当前镜头中心，建完就能看见，不按计数排到屏幕外
        let count = project?.nodes.count ?? 0
        let cascade = Double(count % 5) * 28
        let size = kind == .group ? CGSize(width: 520, height: 420)
                                  : CGSize(width: nodeW, height: nodeH)
        let cx = Double((viewportSize.width / 2 - offset.width) / scale)
            - Double(size.width) / 2 + cascade
        let cy = Double((viewportSize.height / 2 - offset.height) / scale)
            - Double(size.height) / 2 + cascade
        let title: String
        switch kind {
        case .storyboard: title = "分镜脚本"
        case .group: title = "新分组"
        case .subject: title = "新主体"
        default: title = "新\(kind.label)节点"
        }
        var node = CanvasNode(kind: kind, title: title, x: cx, y: cy)
        if kind == .subject {
            // 主体节点背后必须有一张主体卡，建节点时一起建。
            let card = SubjectCard(name: "新主体", kind: "角色", desc: "")
            node.subjectID = card.id
            store.mutateProject(id: projectID) { p in
                p.subjects.append(card)
                p.nodes.append(node)
            }
        } else {
            store.mutateProject(id: projectID) { $0.nodes.append(node) }
        }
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
        let visible = CanvasMath.anyNodeVisible(
            nodes: project.nodes.map { (x: $0.x, y: $0.y) },
            offset: offset, scale: Double(scale), viewport: size)
        if !visible { fit(size: size) }
    }
    private func fitTo(nodes: [CanvasNode], size: CGSize) {
        let cam = CanvasMath.focusTransform(
            nodes: nodes.map { (x: $0.x, y: $0.y) }, viewport: size)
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
            nodes: project.nodes.map { (x: $0.x, y: $0.y) }, viewport: size)
        scale = CGFloat(cam.scale); lastScale = scale
        offset = cam.offset; lastOffset = offset
    }
}
