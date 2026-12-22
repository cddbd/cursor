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

    private let nodeW: CGFloat = 210
    private let nodeH: CGFloat = 250

    var body: some View {
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    Theme.bg.ignoresSafeArea()
                        .contentShape(Rectangle())
                        .gesture(panGesture)
                        .simultaneousGesture(zoomGesture)
                    grid(size: geo.size)
                    if let project {
                        connectionsLayer(project)
                        ForEach(project.nodes) { node in
                            nodeCard(node, projectID: project.id)
                                .frame(width: nodeW, height: nodeH)
                                .scaleEffect(scale)
                                .position(x: offset.width + (CGFloat(node.x) + nodeW / 2) * scale,
                                          y: offset.height + (CGFloat(node.y) + nodeH / 2) * scale)
                        }
                        if project.nodes.isEmpty {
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
                            }
                            .frame(width: geo.size.width, height: geo.size.height)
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
                .overlay(alignment: .bottomTrailing) {
                    if let project, !project.nodes.isEmpty {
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
                    Button { fit(size: viewportSize) } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }
                    Menu {
                        Button { addNode(.text) } label: { Label("文字节点", systemImage: "text.alignleft") }
                        Button { addNode(.image) } label: { Label("图片节点", systemImage: "photo") }
                        Button { addNode(.video) } label: { Label("视频节点", systemImage: "film") }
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
    }

    private struct IdentifiedID: Identifiable { var id: UUID }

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
        CGPoint(x: offset.width + (CGFloat(node.x) + (right ? nodeW : 0)) * scale,
                y: offset.height + (CGFloat(node.y) + nodeH / 2) * scale)
    }

    private func connectionsLayer(_ project: Project) -> some View {
        Canvas { ctx, _ in
            for conn in project.connections {
                guard let a = project.nodes.first(where: { $0.id == conn.from }),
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

    private func nodeCard(_ node: CanvasNode, projectID: UUID) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: node.kind.icon).foregroundColor(Theme.accent)
                Text(node.title).font(.subheadline).fontWeight(.semibold).lineLimit(1)
                Spacer()
                if node.kind != .text { StatusBadge(status: node.status, progress: node.progress) }
            }
            .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 8)
            ZStack {
                Rectangle().fill(Color.black.opacity(0.45))
                if node.kind == .image, let urlStr = node.resultURL, let url = URL(string: urlStr) {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image { image.resizable().scaledToFill() }
                        else { ProgressView() }
                    }
                } else if node.kind == .video, node.resultURL != nil {
                    // 卡片内不放播放器（会抢走点按/拖动）；点开节点在编辑页播放
                    VStack(spacing: 6) {
                        Image(systemName: "play.circle.fill").font(.largeTitle)
                            .foregroundColor(Theme.accent)
                        Text("视频已生成，点开播放").font(.caption).foregroundColor(Theme.muted)
                    }
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: node.kind.icon).font(.title2).foregroundColor(Theme.muted)
                        Text(node.prompt.isEmpty ? "点开编辑提示词" : node.prompt)
                            .font(.caption).foregroundColor(Theme.muted)
                            .lineLimit(5).multilineTextAlignment(.center).padding(.horizontal, 10)
                    }
                }
                if node.status == .running || node.status == .queued {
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
                Text(node.kind == .video ? "\(node.aspectRatio) · \(node.duration)秒" : node.aspectRatio)
                    .font(.caption2).foregroundColor(Theme.muted)
                Spacer()
                if node.kind != .text {
                    Button {
                        store.generate(projectID: projectID, nodeID: node.id)
                    } label: {
                        Label(node.status == .failed ? "重试" : "生成",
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
            .stroke(connectFromID == node.id ? Theme.accent : Theme.cardBorder,
                    lineWidth: connectFromID == node.id ? 2 : 1))
        .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
        .onTapGesture {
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
        .gesture(
            DragGesture(minimumDistance: 6)
                .onChanged { value in
                    if dragStart[node.id] == nil {
                        dragStart[node.id] = CGPoint(x: node.x, y: node.y)
                    }
                    guard let start = dragStart[node.id] else { return }
                    let nx = Double(start.x + value.translation.width / scale)
                    let ny = Double(start.y + value.translation.height / scale)
                    store.updateNode(projectID: projectID, nodeID: node.id) { $0.x = nx; $0.y = ny }
                }
                .onEnded { _ in dragStart[node.id] = nil }
        )
    }

    // MARK: Gestures / layout
    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                offset = CGSize(width: lastOffset.width + value.translation.width,
                                height: lastOffset.height + value.translation.height)
            }
            .onEnded { _ in lastOffset = offset }
    }
    private var zoomGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                scale = min(1.5, max(0.15, lastScale * value))
            }
            .onEnded { _ in lastScale = scale; lastOffset = offset }
    }

    private func addNode(_ kind: NodeKind) {
        // 新节点落在当前镜头中心，建完就能看见，不按计数排到屏幕外
        let count = project?.nodes.count ?? 0
        let cascade = Double(count % 5) * 28
        let cx = Double((viewportSize.width / 2 - offset.width) / scale) - Double(nodeW) / 2 + cascade
        let cy = Double((viewportSize.height / 2 - offset.height) / scale) - Double(nodeH) / 2 + cascade
        let node = CanvasNode(kind: kind, title: "新\(kind.label)节点", x: cx, y: cy)
        store.mutateProject(id: projectID) { $0.nodes.append(node) }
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
        let viewport = CGRect(origin: .zero, size: size)
        let anyVisible = project.nodes.contains { node in
            let rect = CGRect(x: offset.width + CGFloat(node.x) * scale,
                              y: offset.height + CGFloat(node.y) * scale,
                              width: nodeW * scale, height: nodeH * scale)
            return rect.intersects(viewport)
        }
        if !anyVisible { fit(size: size) }
    }
    private func fitTo(nodes: [CanvasNode], size: CGSize) {
        let minX = nodes.map { $0.x }.min() ?? 0
        let minY = nodes.map { $0.y }.min() ?? 0
        let maxX = (nodes.map { $0.x }.max() ?? 0) + Double(nodeW)
        let maxY = (nodes.map { $0.y }.max() ?? 0) + Double(nodeH)
        let w = max(1, maxX - minX), h = max(1, maxY - minY)
        // 竖排分镜很高：按宽度定缩放，保证每行可读，上下平移看全
        let s = min(1.0, max(0.3, Double(size.width - 32) / w))
        scale = CGFloat(s); lastScale = scale
        offset = CGSize(width: 16 - CGFloat(minX) * scale,
                        height: 24 - CGFloat(minY) * scale)
        lastOffset = offset
        _ = h
    }
    private func fit(size: CGSize) {
        guard size.width > 10, size.height > 10 else { return }
        fittedProjectID = projectID
        guard let project, !project.nodes.isEmpty else {
            scale = 0.62; lastScale = scale
            offset = CGSize(width: 20, height: 20); lastOffset = offset
            return
        }
        let minX = project.nodes.map { $0.x }.min() ?? 0
        let minY = project.nodes.map { $0.y }.min() ?? 0
        let maxX = (project.nodes.map { $0.x }.max() ?? 0) + Double(nodeW)
        let maxY = (project.nodes.map { $0.y }.max() ?? 0) + Double(nodeH)
        let w = max(1, maxX - minX), h = max(1, maxY - minY)
        let s = min(1.5, max(0.15, min(Double(size.width - 32) / w, Double(size.height - 140) / h)))
        scale = CGFloat(s); lastScale = scale
        offset = CGSize(width: (size.width - CGFloat(w) * scale) / 2 - CGFloat(minX) * scale,
                        height: max(16, (size.height - CGFloat(h) * scale) / 2) - CGFloat(minY) * scale)
        lastOffset = offset
    }
}
