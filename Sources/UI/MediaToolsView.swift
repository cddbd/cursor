import SwiftUI
import AVKit
import PencilKit

/// Phase 5 media tools for one image/video node. Every tool
/// produces a real output staged at the bottom bar:
/// 替换节点结果 / 存为新节点 (grid & panorama: 存为多个新节点).
/// Backend tools （去字幕/超分/拆镜/提取音频/响度） run on the
/// Phase 7 backend when configured + capable; otherwise they show
/// the honest disabled reason, never fake buttons.
struct MediaToolsView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    var projectID: UUID
    var nodeID: UUID

    private var node: CanvasNode? {
        store.node(projectID: projectID, nodeID: nodeID)
    }

    @State private var tool = "crop"
    @State private var sourceImage: UIImage? = nil
    @State private var loading = true
    @State private var notice: String? = nil
    @State private var busy = false
    // Staged output awaiting 替换 / 存为新节点
    @State private var pendingImage: UIImage? = nil
    @State private var pendingPNG = false
    @State private var pendingTitle = ""
    @State private var pendingMany: [UIImage] = []
    @State private var pendingManyTitles: [String] = []
    @State private var pendingManyCols = 2
    // Video
    @State private var videoAsset: AVURLAsset? = nil
    @State private var videoInfo = MediaProcessing.VideoInfo()
    @State private var player: AVPlayer? = nil

    private var imageTools: [(id: String, label: String, icon: String)] {
        [("crop", "裁切", "crop"),
         ("annotate", "标注", "pencil.and.outline"),
         ("grid", "宫格切分", "square.grid.3x3"),
         ("color", "调色", "slider.horizontal.3"),
         ("compare", "对比", "rectangle.split.2x1"),
         ("panorama", "全景", "globe"),
         ("reverse", "反推提示词", "text.magnifyingglass"),
         ("inpaint", "局部重绘", "paintbrush"),
         ("cutout", "抠图", "person.crop.rectangle.badge.xmark"),
         ("transform", "旋转翻转", "rotate.right")]
    }
    private var videoTools: [(id: String, label: String, icon: String)] {
        [("frame", "抽帧/封面", "photo.on.rectangle"),
         ("trim", "截取片段", "scissors"),
         ("info", "视频信息", "info.circle")]
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                toolBar
                Divider().background(Theme.cardBorder)
                ScrollView {
                    VStack(spacing: 16) {
                        content
                        if let notice {
                            Text(notice).font(.subheadline)
                                .foregroundColor(Theme.accent)
                                .frame(maxWidth: .infinity,
                                       alignment: .leading)
                        }
                    }
                    .padding(16)
                    .padding(.bottom, pendingImage != nil
                             || !pendingMany.isEmpty ? 110 : 24)
                }
                .scrollDismissesKeyboard(.immediately)
                if pendingImage != nil || !pendingMany.isEmpty {
                    applyBar
                }
            }
            .background(Theme.bg)
            .navigationTitle("媒体工具 · \(node?.title ?? "")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task { await load() }
            .onDisappear { player?.pause() }
        }
    }

    private var toolBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(node?.kind == .video ? videoTools : imageTools,
                        id: \.id) { item in
                    Button {
                        if tool != item.id,
                           pendingImage != nil || !pendingMany.isEmpty {
                            notice = "已放弃上一个工具未保存的处理结果"
                        }
                        tool = item.id
                        pendingImage = nil
                        pendingMany = []
                    } label: {
                        Label(item.label, systemImage: item.icon)
                            .font(.subheadline)
                            .fontWeight(tool == item.id
                                        ? .semibold : .regular)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(tool == item.id
                                        ? Theme.accent : Theme.card)
                            .foregroundColor(.white)
                            .cornerRadius(999)
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
    }

    @ViewBuilder
    private var content: some View {
        if loading {
            VStack(spacing: 12) {
                ProgressView().tint(Theme.accent)
                Text("正在加载素材…").font(.subheadline)
                    .foregroundColor(Theme.muted)
            }
            .frame(maxWidth: .infinity).padding(.top, 80)
        } else if node?.kind == .video {
            videoContent
        } else if let sourceImage {
            VStack(spacing: 16) {
                imageContent(sourceImage)
                backendEntries
            }
        } else {
            VStack(spacing: 12) {
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.largeTitle).foregroundColor(Theme.muted)
                Text("这个节点还没有图片结果\n先生成一张，或上传参考图，再来用媒体工具")
                    .multilineTextAlignment(.center)
                    .font(.subheadline).foregroundColor(Theme.muted)
            }
            .frame(maxWidth: .infinity).padding(.top, 80)
        }
    }

    @ViewBuilder
    private func imageContent(_ image: UIImage) -> some View {
        switch tool {
        case "annotate":
            AnnotateTool(image: image) { staged in
                stage(staged, png: false, title: "标注")
            }
        case "grid":
            GridTool(image: image) { tiles, cols in
                pendingMany = tiles
                pendingManyCols = cols
                pendingManyTitles = tiles.indices.map {
                    "\(node?.title ?? "图片") 宫格\($0 + 1)"
                }
                pendingImage = nil
            }
        case "color":
            ColorTool(image: image) { staged in
                stage(staged, png: false, title: "调色")
            }
        case "compare":
            CompareTool(image: image, node: node,
                        refsDir: store.refsDir)
        case "panorama":
            PanoramaTool(image: image) { images, titles in
                pendingMany = images
                pendingManyTitles = titles
                pendingManyCols = 2
                pendingImage = nil
            }
        case "reverse":
            ReversePromptTool(image: image, store: store) { prompt in
                store.updateNode(projectID: projectID, nodeID: nodeID) {
                    $0.prompt = prompt
                }
                notice = "已填入节点提示词，关掉这里就能重新生成"
            }
        case "inpaint":
            InpaintTool(image: image, node: node, store: store) { staged in
                stage(staged, png: false, title: "局部重绘")
            }
        case "cutout":
            CutoutTool(image: image) { staged in
                stage(staged, png: true, title: "抠图")
            }
        case "transform":
            TransformTool(image: image) { staged in
                stage(staged, png: false, title: "旋转翻转")
            }
        default:
            CropTool(image: image) { staged in
                stage(staged, png: false, title: "裁切")
            }
        }
    }

    @ViewBuilder
    private var videoContent: some View {
        if let videoAsset {
            switch tool {
            case "trim":
                VideoTrimTool(asset: videoAsset, info: videoInfo,
                              player: player) { start, end in
                    Task { await trim(start: start, end: end) }
                }
            case "info":
                VideoInfoTool(node: node, info: videoInfo,
                              refsDir: store.refsDir) {
                    if store.addNodeToTimeline(projectID: projectID,
                                               nodeID: nodeID) {
                        notice = "已加入时间线（画布工具栏「时间线」里剪辑导出）"
                    } else {
                        notice = "加入时间线失败"
                    }
                }
            default:
                VideoFrameTool(asset: videoAsset, info: videoInfo,
                               player: player) { frame, label in
                    stage(frame, png: false, title: label)
                }
            }
            backendEntries
        } else {
            VStack(spacing: 12) {
                Image(systemName: "film").font(.largeTitle)
                    .foregroundColor(Theme.muted)
                Text("这个节点还没有视频结果\n先生成一条视频，再来抽帧/截取")
                    .multilineTextAlignment(.center)
                    .font(.subheadline).foregroundColor(Theme.muted)
            }
            .frame(maxWidth: .infinity).padding(.top, 80)
        }
    }

    /// Phase 7 backend tools: enabled when the backend is
    /// configured and reports the capability; otherwise the row
    /// shows exactly why it cannot run.
    private var backendEntries: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("云端处理（后端服务）").font(.headline)
                .foregroundColor(.white)
            if node?.kind == .video {
                backendRow(
                    title: "去字幕 / 去水印", icon: "text.badge.xmark",
                    tool: "erase-subtitle") {
                    Menu {
                        Button("模糊遮盖底部字幕带") {
                            runBackend { try await store
                                .backendEraseSubtitle(
                                    projectID: projectID,
                                    nodeID: nodeID, mode: "blur") }
                        }
                        Button("裁掉底部字幕带") {
                            runBackend { try await store
                                .backendEraseSubtitle(
                                    projectID: projectID,
                                    nodeID: nodeID, mode: "crop") }
                        }
                        Button("底部涂黑") {
                            runBackend { try await store
                                .backendEraseSubtitle(
                                    projectID: projectID,
                                    nodeID: nodeID, mode: "black") }
                        }
                    } label: {
                        backendLabel("去字幕 / 去水印",
                                     icon: "text.badge.xmark",
                                     tool: "erase-subtitle")
                    }
                }
                backendButton(title: "自动拆镜",
                              icon: "square.split.2x2",
                              tool: "split-scenes") {
                    try await store.backendSplitScenes(
                        projectID: projectID, nodeID: nodeID)
                }
                backendButton(title: "提取音频为配音节点",
                              icon: "waveform.badge.plus",
                              tool: "extract-audio") {
                    try await extractAudioNode()
                }
                backendButton(title: "响度检测（-15 LUFS 参考）",
                              icon: "speaker.wave.2",
                              tool: "loudness") {
                    try await loudnessCheck()
                }
            } else {
                backendRow(title: "AI 超分", icon: "arrow.up.left.and.arrow.down.right",
                           tool: "upscale") {
                    Menu {
                        Button("放大 2 倍") {
                            runBackend { try await store.backendUpscale(
                                projectID: projectID, nodeID: nodeID,
                                scale: 2) }
                        }
                        Button("放大 4 倍") {
                            runBackend { try await store.backendUpscale(
                                projectID: projectID, nodeID: nodeID,
                                scale: 4) }
                        }
                    } label: {
                        backendLabel(
                            "超分放大",
                            icon: "arrow.up.left.and.arrow.down.right",
                            tool: "upscale")
                    }
                }
            }
            Text(backendHint)
                .font(.caption).foregroundColor(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var backendHint: String {
        if !store.backendConfigured {
            return "在「我的 → 后端服务」填自建后端地址和 Token 后启用"
                + "（部署说明在仓库 server/README.md）。"
        }
        if let capabilities = store.backendCapabilities {
            return "后端能力：" + capabilities.summary
                + "。去字幕是底部字幕带近似处理，超分是 Lanczos 放大，"
                + "都不是 AI 修复，结果会存为新节点。"
        }
        return "后端已配置，点任意一项会先探活；能力缺失时后端会如实报错。"
    }

    @ViewBuilder
    private func backendRow<Content: View>(
        title: String, icon: String, tool: String,
        @ViewBuilder content: () -> Content) -> some View {
        if store.backendUnavailableReason(for: tool) != nil {
            backendLabel(title, icon: icon, tool: tool)
        } else {
            content()
        }
    }

    private func backendLabel(_ title: String, icon: String,
                              tool: String) -> some View {
        let reason = store.backendUnavailableReason(for: tool)
        return HStack {
            Label(title, systemImage: icon)
                .foregroundColor(reason == nil ? .white : Theme.muted)
            Spacer()
            if busy {
                ProgressView().scaleEffect(0.8)
            } else {
                Text(reason ?? "后端处理")
                    .font(.caption)
                    .foregroundColor(reason == nil
                                     ? Theme.accent : Theme.muted)
                    .multilineTextAlignment(.trailing)
            }
        }
        .padding(12).background(Theme.card).cornerRadius(12)
        .opacity(reason == nil ? 1 : 0.65)
    }

    private func backendButton(
        title: String, icon: String, tool: String,
        action: @escaping () async throws -> String) -> some View {
        Button {
            runBackend(action)
        } label: {
            backendLabel(title, icon: icon, tool: tool)
        }
        .disabled(busy
                  || store.backendUnavailableReason(for: tool) != nil)
    }

    private func runBackend(
        _ action: @escaping () async throws -> String) {
        busy = true
        notice = "后端处理中…"
        Task {
            do {
                notice = try await action()
            } catch {
                notice = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
            busy = false
        }
    }

    private func extractAudioNode() async throws -> String {
        guard let node else {
            throw BackendError.notFound(message: "节点不存在")
        }
        let (data, url) = try await store.nodeVideoSource(node)
        let audio = try await store.backendClient.extractAudio(
            videoData: data, videoURL: url)
        guard let file = MediaProcessing.saveData(
            audio, refsDir: store.refsDir, prefix: "extracted",
            ext: "m4a") else {
            throw BackendError.badResponse(message: "保存音频失败")
        }
        store.mutateProject(id: projectID) { project in
            let audioNode = CanvasNode(
                kind: .audio, title: "\(node.title) 音频",
                prompt: "", x: node.x + 280, y: node.y + 290,
                status: .done, progress: 100, audioFile: file)
            project.nodes.append(audioNode)
            project.connections.append(
                Connection(from: nodeID, to: audioNode.id))
        }
        return "音频已提取为配音节点"
    }

    private func loudnessCheck() async throws -> String {
        guard let node else {
            throw BackendError.notFound(message: "节点不存在")
        }
        let (data, url) = try await store.nodeVideoSource(node)
        let result = try await store.backendClient.loudness(
            videoURL: url, videoData: data, normalize: false)
        return result.summary
    }

    private var applyBar: some View {
        VStack(spacing: 10) {
            if !pendingMany.isEmpty {
                PrimaryButton(
                    title: "存为 \(pendingMany.count) 个新节点",
                    icon: "square.grid.3x3", busy: busy) {
                    applyMany()
                }
            } else if node?.kind == .video {
                PrimaryButton(title: "存为图片节点",
                              icon: "photo.badge.plus", busy: busy) {
                    applyAsNewNode(kind: .image)
                }
            } else {
                HStack(spacing: 10) {
                    PrimaryButton(title: "替换节点结果",
                                  icon: "arrow.triangle.2.circlepath",
                                  busy: busy) { applyReplace() }
                    Button { applyAsNewNode(kind: .image) } label: {
                        Text("存为新节点").fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(Theme.card)
                            .foregroundColor(.white).cornerRadius(14)
                    }
                }
            }
            Button("取消这次处理") {
                pendingImage = nil
                pendingMany = []
            }
            .font(.subheadline).foregroundColor(Theme.muted)
        }
        .padding(14)
        .background(Theme.card)
    }

    // MARK: Actions

    private func load() async {
        // Backend probing must not block showing the media itself.
        Task { await store.refreshBackendCapabilities() }
        guard let node else { loading = false; return }
        if node.kind == .video {
            tool = "frame"
            videoAsset = MediaProcessing.videoAsset(
                node, refsDir: store.refsDir)
            if let videoAsset {
                videoInfo = await MediaProcessing.videoInfo(videoAsset)
                player = AVPlayer(url: videoAsset.url)
            }
        } else {
            sourceImage = await MediaProcessing.loadNodeImage(
                node, refsDir: store.refsDir)
        }
        loading = false
    }

    private func stage(_ image: UIImage, png: Bool, title: String) {
        pendingImage = image
        pendingPNG = png
        pendingTitle = title
        pendingMany = []
        notice = "已处理好，点下面「替换节点结果」或「存为新节点」"
    }

    private func applyReplace() {
        guard let pendingImage else { return }
        busy = true
        if let file = MediaProcessing.saveImage(
            pendingImage, refsDir: store.refsDir,
            prefix: "media", png: pendingPNG) {
            store.replaceNodeResult(projectID: projectID,
                                    nodeID: nodeID, file: file)
            sourceImage = pendingImage
            notice = "已替换节点结果（原结果在生成历史里）"
            self.pendingImage = nil
        } else {
            notice = "保存失败，存储空间可能不足。处理结果还保留着，腾出空间再点一次"
        }
        busy = false
    }

    private func applyAsNewNode(kind: NodeKind) {
        guard let pendingImage, let node else { return }
        busy = true
        if let file = MediaProcessing.saveImage(
            pendingImage, refsDir: store.refsDir,
            prefix: "media", png: pendingPNG) {
            store.addMediaNode(
                projectID: projectID, kind: kind,
                title: "\(node.title) \(pendingTitle)",
                prompt: node.prompt, file: file, near: node,
                connectFrom: nodeID)
            notice = "已存为新节点（连在原节点后面）"
            self.pendingImage = nil
        } else {
            notice = "保存失败，存储空间可能不足。处理结果还保留着，腾出空间再点一次"
        }
        busy = false
    }

    private func applyMany() {
        guard let node, !pendingMany.isEmpty else { return }
        busy = true
        // Pair file with its title at save time: enumerating only
        // the successes afterwards mislabels every tile after a
        // failed save.
        var saved: [(index: Int, file: String, title: String)] = []
        for (index, image) in pendingMany.enumerated() {
            if let file = MediaProcessing.saveImage(
                image, refsDir: store.refsDir, prefix: "tile") {
                saved.append((index, file,
                              pendingManyTitles.indices.contains(index)
                                ? pendingManyTitles[index]
                                : "切分 \(index + 1)"))
            }
        }
        let cols = max(1, pendingManyCols)
        let originX = node.x + 300
        let originY = node.y
        store.mutateProject(id: projectID) { project in
            for entry in saved {
                let index = entry.index
                let tile = CanvasNode(
                    kind: .image,
                    title: entry.title,
                    prompt: node.prompt,
                    x: originX + Double(index % cols) * 250,
                    y: originY + Double(index / cols) * 290,
                    status: .done, progress: 100,
                    localResultFile: entry.file)
                project.nodes.append(tile)
                project.connections.append(
                    Connection(from: nodeID, to: tile.id))
            }
        }
        if saved.count == pendingMany.count {
            notice = "已生成 \(saved.count) 个新节点（画布上网格排布）"
            pendingMany = []
        } else {
            notice = "只保存成功 \(saved.count)/\(pendingMany.count) 个"
                + "（存储空间可能不足），其余处理结果还保留着；"
                + "注意再点一次会把已成功的也再存一份"
        }
        busy = false
    }

    private func trim(start: Double, end: Double) async {
        guard let videoAsset, let node else { return }
        busy = true
        notice = "正在截取片段…"
        if let file = await MediaProcessing.trimVideo(
            asset: videoAsset, start: start, end: end,
            refsDir: store.refsDir) {
            store.addMediaNode(
                projectID: projectID, kind: .video,
                title: "\(node.title) 片段", prompt: node.prompt,
                file: file, near: node, connectFrom: nodeID)
            notice = "片段已存为新视频节点"
        } else {
            notice = "截取失败：这条视频可能还没下载完整，换个时间段再试"
        }
        busy = false
    }
}

// MARK: - PencilKit wrapper (annotate + inpaint mask)

struct PencilCanvas: UIViewRepresentable {
    @Binding var drawing: PKDrawing
    var color: UIColor
    var width: CGFloat
    var undoToken: Int

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.drawingPolicy = .anyInput
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.delegate = context.coordinator
        canvas.tool = PKInkingTool(.pen, color: color, width: width)
        context.coordinator.canvas = canvas
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        canvas.tool = PKInkingTool(.pen, color: color, width: width)
        if canvas.drawing != drawing {
            canvas.drawing = drawing
        }
        if context.coordinator.lastUndoToken != undoToken {
            context.coordinator.lastUndoToken = undoToken
            canvas.undoManager?.undo()
            drawing = canvas.drawing
        }
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: PencilCanvas
        weak var canvas: PKCanvasView?
        var lastUndoToken = 0
        init(_ parent: PencilCanvas) { self.parent = parent }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            parent.drawing = canvasView.drawing
        }
    }
}

/// Image with a drawing layer exactly over it; reports the canvas
/// size so the drawing can be exported at image resolution.
struct DrawingOverlay: View {
    var image: UIImage
    @Binding var drawing: PKDrawing
    var color: UIColor
    var width: CGFloat
    var undoToken: Int
    var overlayOpacity: Double = 1
    @Binding var canvasSize: CGSize

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Image(uiImage: image).resizable().scaledToFit()
                PencilCanvas(drawing: $drawing, color: color,
                             width: width, undoToken: undoToken)
                    .opacity(overlayOpacity)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear { canvasSize = geo.size }
            .onChange(of: geo.size) { canvasSize = $0 }
        }
        .aspectRatio(image.size.width / max(1, image.size.height),
                     contentMode: .fit)
        .cornerRadius(12).clipped()
    }

    /// Drawing rendered at source-image resolution.
    func exportedDrawing() -> UIImage? {
        guard canvasSize.width > 0 else { return nil }
        return drawing.image(
            from: CGRect(origin: .zero, size: canvasSize),
            scale: image.size.width / canvasSize.width)
    }
}

// MARK: - Crop

struct CropTool: View {
    var image: UIImage
    var onStage: (UIImage) -> Void
    @State private var aspectLabel = "自由"
    @State private var cropNorm = CGRect(x: 0.1, y: 0.1,
                                         width: 0.8, height: 0.8)
    @State private var dragStart: CGRect? = nil
    @State private var resizeStart: CGRect? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(MediaMath.cropAspects, id: \.label) { preset in
                        Button {
                            aspectLabel = preset.label
                            resetCrop()
                        } label: {
                            Text(preset.label).font(.subheadline)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(aspectLabel == preset.label
                                            ? Theme.accent : Theme.card)
                                .foregroundColor(.white)
                                .cornerRadius(999)
                        }
                    }
                }
            }
            GeometryReader { geo in
                let rect = displayRect(in: geo.size)
                ZStack(alignment: .topLeading) {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: geo.size.width,
                               height: geo.size.height).clipped()
                    Path { path in
                        path.addRect(CGRect(origin: .zero, size: geo.size))
                        path.addRect(rect)
                    }
                    .fill(Color.black.opacity(0.55),
                          style: FillStyle(eoFill: true))
                    Rectangle().stroke(Theme.accent, lineWidth: 2)
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                        .gesture(moveGesture(in: geo.size))
                    Circle().fill(Theme.accent)
                        .frame(width: 26, height: 26)
                        .overlay(Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.caption2).foregroundColor(.white))
                        .offset(x: rect.maxX - 13, y: rect.maxY - 13)
                        .gesture(resizeGesture(in: geo.size))
                }
            }
            .aspectRatio(image.size.width / max(1, image.size.height),
                         contentMode: .fit)
            .cornerRadius(12).clipped()
            Text("拖动框移动，拖右下角圆点缩放。")
                .font(.caption).foregroundColor(Theme.muted)
            PrimaryButton(title: "应用裁切", icon: "crop") {
                let rect = CGRect(
                    x: cropNorm.minX * image.size.width,
                    y: cropNorm.minY * image.size.height,
                    width: cropNorm.width * image.size.width,
                    height: cropNorm.height * image.size.height)
                if let cropped = MediaProcessing.crop(image, rect: rect) {
                    onStage(cropped)
                }
            }
        }
        .onAppear { resetCrop() }
    }

    private func resetCrop() {
        let rect = MediaMath.cropRect(
            size: image.size,
            aspect: MediaMath.aspectRatio(forLabel: aspectLabel))
        let inset = aspectLabel == "自由" ? 0.08 : 0.0
        cropNorm = CGRect(
            x: rect.minX / image.size.width + inset,
            y: rect.minY / image.size.height + inset,
            width: rect.width / image.size.width - inset * 2,
            height: rect.height / image.size.height - inset * 2)
    }

    private func displayRect(in size: CGSize) -> CGRect {
        CGRect(x: cropNorm.minX * size.width,
               y: cropNorm.minY * size.height,
               width: cropNorm.width * size.width,
               height: cropNorm.height * size.height)
    }

    private func clampedNorm(_ rect: CGRect) -> CGRect {
        let bounds = CGSize(width: image.size.width,
                            height: image.size.height)
        let pixel = CGRect(x: rect.minX * bounds.width,
                           y: rect.minY * bounds.height,
                           width: rect.width * bounds.width,
                           height: rect.height * bounds.height)
        let clamped = MediaMath.clampCropRect(
            pixel, in: bounds,
            aspect: MediaMath.aspectRatio(forLabel: aspectLabel))
        return CGRect(x: clamped.minX / bounds.width,
                      y: clamped.minY / bounds.height,
                      width: clamped.width / bounds.width,
                      height: clamped.height / bounds.height)
    }

    private func moveGesture(in size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                if dragStart == nil { dragStart = cropNorm }
                guard let start = dragStart else { return }
                var rect = start
                rect.origin.x += value.translation.width / size.width
                rect.origin.y += value.translation.height / size.height
                cropNorm = clampedNorm(rect)
            }
            .onEnded { _ in dragStart = nil }
    }

    private func resizeGesture(in size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                if resizeStart == nil { resizeStart = cropNorm }
                guard let start = resizeStart else { return }
                var rect = start
                rect.size.width += value.translation.width / size.width
                rect.size.height += value.translation.height / size.height
                cropNorm = clampedNorm(rect)
            }
            .onEnded { _ in resizeStart = nil }
    }
}

// MARK: - Annotate

struct AnnotateTool: View {
    var image: UIImage
    var onStage: (UIImage) -> Void
    @State private var drawing = PKDrawing()
    @State private var colorIndex = 0
    @State private var width: CGFloat = 6
    @State private var undoToken = 0
    @State private var canvasSize = CGSize.zero

    private let colors: [(String, UIColor)] = [
        ("橙", UIColor(red: 0.91, green: 0.42, blue: 0.21, alpha: 1)),
        ("白", .white), ("黑", .black), ("红", .systemRed),
        ("黄", .systemYellow), ("蓝", .systemBlue),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DrawingOverlay(image: image, drawing: $drawing,
                           color: colors[colorIndex].1, width: width,
                           undoToken: undoToken,
                           canvasSize: $canvasSize)
            HStack(spacing: 10) {
                ForEach(colors.indices, id: \.self) { index in
                    Button { colorIndex = index } label: {
                        Circle().fill(Color(colors[index].1))
                            .frame(width: 30, height: 30)
                            .overlay(Circle().stroke(
                                colorIndex == index
                                    ? Theme.accent : Theme.cardBorder,
                                lineWidth: 2))
                    }
                }
                Spacer()
                Button { undoToken += 1 } label: {
                    Label("撤销", systemImage: "arrow.uturn.backward")
                }
                Button(role: .destructive) { drawing = PKDrawing() } label: {
                    Label("清空", systemImage: "trash")
                }
            }
            .font(.subheadline).foregroundColor(Theme.accent)
            HStack {
                Text("笔宽").font(.subheadline).foregroundColor(Theme.muted)
                Slider(value: $width, in: 2...24).tint(Theme.accent)
                Text("\(Int(width))").font(.caption)
                    .foregroundColor(Theme.muted)
            }
            PrimaryButton(title: "应用标注", icon: "pencil.and.outline") {
                let overlay = DrawingOverlay(
                    image: image, drawing: $drawing,
                    color: colors[colorIndex].1, width: width,
                    undoToken: undoToken, canvasSize: $canvasSize)
                if let drawn = overlay.exportedDrawing() {
                    onStage(MediaProcessing.flatten(base: image,
                                                    overlay: drawn))
                }
            }
        }
    }
}

// MARK: - Grid split

struct GridTool: View {
    var image: UIImage
    var onStageMany: ([UIImage], Int) -> Void
    @State private var tiles = 9

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("宫格", selection: $tiles) {
                ForEach(MediaMath.gridPresets, id: \.tiles) { preset in
                    Text("\(preset.tiles) 宫格").tag(preset.tiles)
                }
            }
            .pickerStyle(.segmented)
            GeometryReader { geo in
                let dims = MediaMath.gridDimensions(tiles: tiles)
                ZStack(alignment: .topLeading) {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: geo.size.width,
                               height: geo.size.height).clipped()
                    Path { path in
                        for col in 1..<dims.cols {
                            let x = geo.size.width * CGFloat(col)
                                / CGFloat(dims.cols)
                            path.move(to: CGPoint(x: x, y: 0))
                            path.addLine(to: CGPoint(
                                x: x, y: geo.size.height))
                        }
                        for row in 1..<dims.rows {
                            let y = geo.size.height * CGFloat(row)
                                / CGFloat(dims.rows)
                            path.move(to: CGPoint(x: 0, y: y))
                            path.addLine(to: CGPoint(
                                x: geo.size.width, y: y))
                        }
                    }
                    .stroke(Color.white.opacity(0.85), lineWidth: 1.5)
                }
            }
            .aspectRatio(image.size.width / max(1, image.size.height),
                         contentMode: .fit)
            .cornerRadius(12).clipped()
            Text("切成 \(tiles) 张，每张存为一个图片节点，画布上按宫格排布。")
                .font(.caption).foregroundColor(Theme.muted)
            PrimaryButton(title: "切分 \(tiles) 宫格",
                          icon: "square.grid.3x3") {
                let dims = MediaMath.gridDimensions(tiles: tiles)
                let parts = MediaProcessing.gridSplit(
                    image, cols: dims.cols, rows: dims.rows)
                if !parts.isEmpty { onStageMany(parts, dims.cols) }
            }
        }
    }
}

// MARK: - Color

struct ColorTool: View {
    var image: UIImage
    var onStage: (UIImage) -> Void
    @State private var params = ColorAdjustParams.identity
    @State private var preview: UIImage? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(uiImage: preview ?? image).resizable().scaledToFit()
                .cornerRadius(12)
            slider("亮度", value: $params.brightness, range: -0.5...0.5)
            slider("对比度", value: $params.contrast, range: 0.5...1.5)
            slider("饱和度", value: $params.saturation, range: 0...2)
            slider("色温（冷←→暖）", value: $params.temperature,
                   range: -1...1)
            HStack(spacing: 10) {
                Button("重置") {
                    params = .identity
                    preview = nil
                }
                .font(.subheadline).foregroundColor(Theme.accent)
                Spacer()
            }
            PrimaryButton(title: "应用调色", icon: "slider.horizontal.3") {
                if let adjusted = MediaProcessing.applyColor(
                    image, params: params) {
                    onStage(adjusted)
                }
            }
        }
        .onChange(of: params) { newValue in
            let small = MediaProcessing.downscaled(image, maxSide: 720)
            preview = MediaProcessing.applyColor(small, params: newValue)
        }
    }

    private func slider(_ label: String, value: Binding<Double>,
                        range: ClosedRange<Double>) -> some View {
        HStack {
            Text(label).font(.subheadline).foregroundColor(Theme.muted)
                .frame(width: 110, alignment: .leading)
            Slider(value: value, in: range).tint(Theme.accent)
            Text(String(format: "%.2f", value.wrappedValue))
                .font(.caption).foregroundColor(Theme.muted)
                .frame(width: 44, alignment: .trailing)
        }
    }
}

// MARK: - Compare

struct CompareTool: View {
    var image: UIImage
    var node: CanvasNode?
    var refsDir: URL
    @State private var other: UIImage? = nil
    @State private var otherLabel = ""
    @State private var fraction: CGFloat = 0.5
    @State private var loadingOther = false
    @State private var otherError: String? = nil
    @State private var loadToken = 0

    private var candidates: [(label: String, url: String)] {
        guard let node else { return [] }
        var list: [(String, String)] = []
        for (index, url) in node.resultURLs.enumerated() {
            list.append(("同批第 \(index + 2) 张", url))
        }
        for (index, url) in node.historyURLs.reversed().enumerated() {
            list.append(("历史版本 \(index + 1)", url))
        }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if candidates.isEmpty && node?.referenceFile == nil {
                Text("没有可对比的第二张图。生成多张（数量>1）、重新生成出历史版本、或上传参考图后，这里就能左右滑动对比。")
                    .font(.subheadline).foregroundColor(Theme.muted)
                Image(uiImage: image).resizable().scaledToFit()
                    .cornerRadius(12)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(candidates, id: \.url) { candidate in
                            Button {
                                Task {
                                    await loadOther(
                                        label: candidate.label,
                                        url: candidate.url)
                                }
                            } label: {
                                Text(candidate.label).font(.subheadline)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(otherLabel == candidate.label
                                                ? Theme.accent : Theme.card)
                                    .foregroundColor(.white)
                                    .cornerRadius(999)
                            }
                        }
                        if let ref = node?.referenceFile {
                            Button {
                                otherLabel = "参考图"
                                other = UIImage(contentsOfFile:
                                    refsDir.appendingPathComponent(ref).path)
                                    .map(MediaProcessing.normalized)
                            } label: {
                                Text("参考图").font(.subheadline)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(otherLabel == "参考图"
                                                ? Theme.accent : Theme.card)
                                    .foregroundColor(.white)
                                    .cornerRadius(999)
                            }
                        }
                    }
                }
                if loadingOther {
                    ProgressView().tint(Theme.accent)
                } else if let otherError {
                    Text(otherError).font(.subheadline)
                        .foregroundColor(.red)
                    Image(uiImage: image).resizable().scaledToFit()
                        .cornerRadius(12)
                } else if let other {
                    GeometryReader { geo in
                        ZStack(alignment: .topLeading) {
                            Image(uiImage: other).resizable()
                                .scaledToFill()
                                .frame(width: geo.size.width,
                                       height: geo.size.height)
                                .clipped()
                            Image(uiImage: image).resizable()
                                .scaledToFill()
                                .frame(width: geo.size.width,
                                       height: geo.size.height)
                                .clipped()
                                .mask(alignment: .leading) {
                                    Rectangle()
                                        .frame(width: geo.size.width
                                               * fraction)
                                }
                            Rectangle().fill(Color.white)
                                .frame(width: 2, height: geo.size.height)
                                .offset(x: geo.size.width * fraction - 1)
                            Text("当前").font(.caption2).fontWeight(.bold)
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(Color.black.opacity(0.55))
                                .foregroundColor(.white).cornerRadius(6)
                                .offset(x: 8, y: 8)
                            Text(otherLabel).font(.caption2)
                                .fontWeight(.bold)
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(Color.black.opacity(0.55))
                                .foregroundColor(.white).cornerRadius(6)
                                .offset(x: geo.size.width - 76, y: 8)
                        }
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                fraction = MediaMath.compareFraction(
                                    x: value.location.x,
                                    width: geo.size.width)
                            })
                    }
                    .aspectRatio(image.size.width
                                 / max(1, image.size.height),
                                 contentMode: .fit)
                    .cornerRadius(12).clipped()
                    Text("在图上左右拖动滑杆对比。")
                        .font(.caption).foregroundColor(Theme.muted)
                } else {
                    Text("选一张图开始对比。").font(.subheadline)
                        .foregroundColor(Theme.muted)
                    Image(uiImage: image).resizable().scaledToFit()
                        .cornerRadius(12)
                }
            }
        }
        .task {
            if other == nil, let first = candidates.first {
                await loadOther(label: first.label, url: first.url)
            }
        }
    }

    private func loadOther(label: String, url: String) async {
        loadToken += 1
        let token = loadToken
        loadingOther = true
        otherError = nil
        otherLabel = label
        let loaded = await MediaProcessing.loadImage(urlString: url)
        // A slower earlier tap must not overwrite the newer pick.
        guard token == loadToken else { return }
        other = loaded
        if loaded == nil {
            otherError = "「\(label)」加载失败，链接可能已过期"
        }
        loadingOther = false
    }
}

// MARK: - Panorama

struct PanoramaTool: View {
    var image: UIImage
    var onStageMany: ([UIImage], [String]) -> Void
    @State private var yaw: Double = 0
    @State private var pitch: Double = 0
    @State private var fov: Double = 75
    @State private var dragStart: (yaw: Double, pitch: Double)? = nil

    private var preview: UIImage? {
        let small = MediaProcessing.downscaled(image, maxSide: 1200)
        return MediaProcessing.cropSegments(
            small,
            segments: MediaMath.panoramaSegments(
                size: small.size, yaw: yaw, pitch: pitch, fov: fov))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let preview {
                Image(uiImage: preview).resizable().scaledToFit()
                    .cornerRadius(12)
                    .gesture(DragGesture()
                        .onChanged { value in
                            if dragStart == nil {
                                dragStart = (yaw, pitch)
                            }
                            guard let start = dragStart else { return }
                            yaw = MediaMath.clampYaw(
                                start.yaw
                                    - Double(value.translation.width) / 3)
                            pitch = MediaMath.clampPitch(
                                start.pitch
                                    + Double(value.translation.height) / 4)
                        }
                        .onEnded { _ in dragStart = nil })
            }
            HStack {
                Text("视角 \(Int(fov))°").font(.subheadline)
                    .foregroundColor(Theme.muted)
                Slider(value: $fov, in: 30...120).tint(Theme.accent)
            }
            Text("拖动环视（偏航 \(Int(yaw))° · 俯仰 \(Int(pitch))°）。这是等距柱状图的偏移取景，不是真 3D 投影；四向导出把前/右/后/左各存为一个图片节点。")
                .font(.caption).foregroundColor(Theme.muted)
            PrimaryButton(title: "四向导出（前/右/后/左）",
                          icon: "globe") {
                let parts = MediaMath.panoramaDirectionSegments(
                    size: image.size)
                var images: [UIImage] = []
                var titles: [String] = []
                for part in parts {
                    if let cropped = MediaProcessing.cropSegments(
                        image, segments: part.segments) {
                        images.append(cropped)
                        titles.append("全景 \(part.label)")
                    }
                }
                if !images.isEmpty { onStageMany(images, titles) }
            }
        }
    }
}

// MARK: - Reverse prompt

struct ReversePromptTool: View {
    var image: UIImage
    var store: AppStore
    var onFill: (String) -> Void
    @State private var result = ""
    @State private var busy = false
    @State private var error: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(uiImage: image).resizable().scaledToFit()
                .frame(maxHeight: 300).cornerRadius(12)
            Text("把图发给当前文本模型（\(store.textModel)）反推生图提示词。模型需要能看图；看不了会直接报错，不会编一个。")
                .font(.caption).foregroundColor(Theme.muted)
            PrimaryButton(title: "反推提示词",
                          icon: "text.magnifyingglass", busy: busy) {
                Task { await run() }
            }
            if let error {
                Text(error).font(.subheadline).foregroundColor(.red)
            }
            if !result.isEmpty {
                Text(result).font(.subheadline).foregroundColor(.white)
                    .padding(12).background(Theme.card).cornerRadius(12)
                HStack(spacing: 10) {
                    PrimaryButton(title: "填入节点提示词（覆盖原提示词）",
                                  icon: "text.badge.plus") {
                        onFill(result)
                    }
                    Button {
                        UIPasteboard.general.string = result
                    } label: {
                        Text("复制").fontWeight(.semibold)
                            .padding(.horizontal, 18).padding(.vertical, 13)
                            .background(Theme.card)
                            .foregroundColor(.white).cornerRadius(14)
                    }
                }
            }
        }
    }

    private func run() async {
        busy = true
        error = nil
        let small = MediaProcessing.downscaled(image, maxSide: 1024)
        guard let data = small.jpegData(compressionQuality: 0.85) else {
            error = "图片编码失败"
            busy = false
            return
        }
        do {
            result = try await store.api.describeImage(
                model: store.textModel, imageData: data,
                instruction: "仔细看这张图，反推一段可直接用于 AI 生图的中文提示词："
                    + "主体、场景、光线、构图、画风、色调都写具体。只输出提示词本身，不要解释。")
        } catch {
            self.error = "反推失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
        }
        busy = false
    }
}

// MARK: - Inpaint (mask)

struct InpaintTool: View {
    var image: UIImage
    var node: CanvasNode?
    var store: AppStore
    var onStage: (UIImage) -> Void
    @State private var drawing = PKDrawing()
    @State private var width: CGFloat = 28
    @State private var undoToken = 0
    @State private var canvasSize = CGSize.zero
    @State private var prompt = ""
    @State private var busy = false
    @State private var error: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DrawingOverlay(image: image, drawing: $drawing,
                           color: .systemRed, width: width,
                           undoToken: undoToken, overlayOpacity: 0.55,
                           canvasSize: $canvasSize)
            HStack {
                Text("涂抹要重绘的区域").font(.subheadline)
                    .foregroundColor(Theme.muted)
                Spacer()
                Button { undoToken += 1 } label: {
                    Label("撤销", systemImage: "arrow.uturn.backward")
                }
                Button(role: .destructive) { drawing = PKDrawing() } label: {
                    Label("清空", systemImage: "trash")
                }
            }
            .font(.subheadline).foregroundColor(Theme.accent)
            HStack {
                Text("笔宽").font(.subheadline).foregroundColor(Theme.muted)
                Slider(value: $width, in: 8...80).tint(Theme.accent)
            }
            TextField("涂抹区域要变成什么（如：一把红伞）", text: $prompt)
                .submitLabel(.done)
                .padding(12).background(Theme.card).cornerRadius(12)
                .foregroundColor(.white)
            Text("蒙版随图发给渠道的 images/edits 接口；渠道不支持蒙版时会报错或整图重绘，结果先预览再决定替换。")
                .font(.caption).foregroundColor(Theme.muted)
            PrimaryButton(title: "开始局部重绘", icon: "paintbrush",
                          busy: busy) {
                Task { await run() }
            }
            if let error {
                Text(error).font(.subheadline).foregroundColor(.red)
            }
        }
        .onAppear {
            if prompt.isEmpty { prompt = node?.prompt ?? "" }
        }
    }

    private func run() async {
        let overlay = DrawingOverlay(
            image: image, drawing: $drawing, color: .systemRed,
            width: width, undoToken: undoToken, overlayOpacity: 0.55,
            canvasSize: $canvasSize)
        guard let drawn = overlay.exportedDrawing(),
              let mask = MediaProcessing.maskPNG(
                  drawing: drawn, size: image.size),
              let source = image.pngData()
        else {
            error = "先涂抹要重绘的区域"
            return
        }
        if drawing.strokes.isEmpty {
            error = "先涂抹要重绘的区域"
            return
        }
        busy = true
        error = nil
        do {
            let url = try await store.api.editImageWithMask(
                model: store.imageModel,
                prompt: prompt.isEmpty ? (node?.prompt ?? "") : prompt,
                aspectRatio: node?.aspectRatio ?? "9:16",
                imageData: source, maskData: mask) { _, _ in }
            if let result = await MediaProcessing.loadImage(
                urlString: url) {
                onStage(result)
            } else {
                error = "重绘完成但结果图下载失败：\(url)"
            }
        } catch {
            self.error = "局部重绘失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
        }
        busy = false
    }
}

// MARK: - Cutout

struct CutoutTool: View {
    var image: UIImage
    var onStage: (UIImage) -> Void
    @State private var tolerance: Double = 0.35
    @State private var preview: UIImage? = nil
    @State private var cutoutError: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ZStack {
                Checkerboard()
                Image(uiImage: preview ?? image).resizable()
                    .scaledToFit()
            }
            .cornerRadius(12).clipped()
            Text(MediaProcessing.smartCutoutAvailable
                 ? "智能抠图用系统 Vision 前景蒙版（iOS 17+）。下面还有纯色背景去除：按四角颜色抠掉接近的背景，适合纯色/近纯色背景图。"
                 : "智能抠图（Vision 前景蒙版）需要 iOS 17，本机系统暂不支持。下面是纯色背景去除：按四角颜色抠掉接近的背景，适合纯色/近纯色背景图，复杂背景效果有限。")
                .font(.caption).foregroundColor(Theme.muted)
            if MediaProcessing.smartCutoutAvailable {
                PrimaryButton(title: "智能抠图（透明 PNG）",
                              icon: "person.crop.rectangle.badge.xmark") {
                    if let cut = MediaProcessing.smartCutout(image) {
                        cutoutError = nil
                        preview = cut
                        onStage(cut)
                    } else {
                        cutoutError = "智能抠图没识别到前景主体，试试下面的纯色背景去除"
                    }
                }
            }
            if let cutoutError {
                Text(cutoutError).font(.subheadline)
                    .foregroundColor(.red)
            }
            HStack {
                Text("容差").font(.subheadline).foregroundColor(Theme.muted)
                Slider(value: $tolerance, in: 0.05...0.9)
                    .tint(Theme.accent)
                Text(String(format: "%.2f", tolerance)).font(.caption)
                    .foregroundColor(Theme.muted)
            }
            PrimaryButton(title: "去除纯色背景（透明 PNG）",
                          icon: "person.crop.rectangle.badge.xmark") {
                if let cut = MediaProcessing.removeSolidBackground(
                    image, tolerance: tolerance) {
                    preview = cut
                    onStage(cut)
                }
            }
        }
        .onChange(of: tolerance) { newValue in
            preview = MediaProcessing.removeSolidBackground(
                MediaProcessing.downscaled(image, maxSide: 720),
                tolerance: newValue)
        }
    }
}

struct Checkerboard: View {
    var body: some View {
        Canvas { ctx, size in
            let side: CGFloat = 14
            var row = 0
            var y: CGFloat = 0
            while y < size.height {
                var col = 0
                var x: CGFloat = 0
                while x < size.width {
                    let dark = (row + col) % 2 == 0
                    ctx.fill(
                        Path(CGRect(x: x, y: y, width: side,
                                    height: side)),
                        with: .color(dark ? Color.white.opacity(0.16)
                                     : Color.white.opacity(0.05)))
                    x += side
                    col += 1
                }
                y += side
                row += 1
            }
        }
    }
}

// MARK: - Rotate / flip

struct TransformTool: View {
    var image: UIImage
    var onStage: (UIImage) -> Void
    @State private var working: UIImage? = nil
    @State private var ops: [ImageTransformOp] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(uiImage: working ?? image).resizable().scaledToFit()
                .cornerRadius(12)
            HStack(spacing: 10) {
                ForEach(ImageTransformOp.allCases, id: \.rawValue) { op in
                    Button {
                        working = MediaProcessing.transform(
                            working ?? image, op: op)
                        ops.append(op)
                    } label: {
                        Text(op.label).font(.subheadline)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(Theme.card)
                            .foregroundColor(.white).cornerRadius(10)
                    }
                }
            }
            if !ops.isEmpty {
                Text("已应用：\(ops.map { $0.label }.joined(separator: " → "))")
                    .font(.caption).foregroundColor(Theme.muted)
                HStack(spacing: 10) {
                    PrimaryButton(title: "应用旋转翻转",
                                  icon: "rotate.right") {
                        if let working { onStage(working) }
                    }
                    Button("重置") {
                        working = nil
                        ops = []
                    }
                    .font(.subheadline).foregroundColor(Theme.accent)
                }
            }
        }
    }
}

// MARK: - Video tools

struct VideoFrameTool: View {
    var asset: AVURLAsset
    var info: MediaProcessing.VideoInfo
    var player: AVPlayer?
    var onStage: (UIImage, String) -> Void
    @State private var time: Double = 0
    @State private var busy = false
    @State private var error: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let player {
                VideoPlayer(player: player).frame(height: 380)
                    .cornerRadius(12)
            }
            HStack {
                Text("时间 \(String(format: "%.1f", time))s / "
                     + "\(String(format: "%.1f", info.duration))s")
                    .font(.subheadline).foregroundColor(Theme.muted)
                Spacer()
            }
            Slider(value: $time,
                   in: 0...max(0.1, info.duration)) { editing in
                if !editing {
                    player?.seek(to: CMTime(
                        seconds: time, preferredTimescale: 600))
                }
            }
            .tint(Theme.accent)
            HStack(spacing: 10) {
                PrimaryButton(title: "抽当前帧", icon: "photo",
                              busy: busy) {
                    Task { await extract(at: time, label: "抽帧") }
                }
                Button {
                    Task { await extract(at: 0, label: "封面") }
                } label: {
                    Text("提取封面（首帧）").fontWeight(.semibold)
                        .padding(.horizontal, 14).padding(.vertical, 13)
                        .background(Theme.card).foregroundColor(.white)
                        .cornerRadius(14)
                }
            }
            if let error {
                Text(error).font(.subheadline).foregroundColor(.red)
            }
        }
    }

    private func extract(at seconds: Double, label: String) async {
        busy = true
        error = nil
        // Extracting at exactly the duration has no frame.
        let clamped = info.duration > 0
            ? min(max(0, seconds), max(0, info.duration - 0.05))
            : max(0, seconds)
        if let frame = await MediaProcessing.extractFrame(
            asset: asset, at: clamped) {
            onStage(frame, label)
        } else {
            error = "抽帧失败：视频可能还没下载完整"
        }
        busy = false
    }
}

struct VideoTrimTool: View {
    var asset: AVURLAsset
    var info: MediaProcessing.VideoInfo
    var player: AVPlayer?
    var onTrim: (Double, Double) -> Void
    @State private var start: Double = 0
    @State private var end: Double = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let player {
                VideoPlayer(player: player).frame(height: 380)
                    .cornerRadius(12)
            }
            HStack {
                Text("开始 \(String(format: "%.1f", start))s")
                    .font(.subheadline).foregroundColor(Theme.muted)
                    .frame(width: 110, alignment: .leading)
                Slider(value: $start,
                       in: 0...max(0.1, info.duration)) { editing in
                    if !editing {
                        if start >= end { end = min(info.duration,
                                                    start + 0.5) }
                        player?.seek(to: CMTime(
                            seconds: start, preferredTimescale: 600))
                    }
                }
                .tint(Theme.accent)
            }
            HStack {
                Text("结束 \(String(format: "%.1f", end))s")
                    .font(.subheadline).foregroundColor(Theme.muted)
                    .frame(width: 110, alignment: .leading)
                Slider(value: $end,
                       in: 0...max(0.1, info.duration)) { editing in
                    if !editing && end <= start {
                        start = max(0, end - 0.5)
                    }
                }
                .tint(Theme.accent)
            }
            Text(info.duration > 0
                 ? "截取 \(String(format: "%.1f", max(0, end - start))) 秒，重新编码为 mp4 存为新视频节点。"
                 : "读不到这条视频的时长（链接可能已过期或还没下载完整），截取不可用。")
                .font(.caption)
                .foregroundColor(info.duration > 0 ? Theme.muted : .red)
            PrimaryButton(title: "截取片段", icon: "scissors") {
                onTrim(start, end)
            }
            .disabled(end <= start)
        }
        .onAppear {
            if end == 0 { end = info.duration }
        }
    }
}

struct VideoInfoTool: View {
    var node: CanvasNode?
    var info: MediaProcessing.VideoInfo
    var refsDir: URL
    var onAddToTimeline: () -> Void

    private var fileSizeText: String {
        guard let node,
              let url = node.resultDisplayURL(refsDir: refsDir),
              url.isFileURL,
              let attrs = try? FileManager.default.attributesOfItem(
                  atPath: url.path),
              let size = attrs[.size] as? NSNumber
        else { return "远程文件（未下载）" }
        return ByteCountFormatter.string(
            fromByteCount: size.int64Value, countStyle: .file)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 0) {
                row("时长", String(format: "%.1f 秒", info.duration))
                row("分辨率", info.width > 0
                    ? "\(info.width) × \(info.height)" : "未知")
                row("声音", info.hasAudio ? "有音轨" : "无音轨")
                row("文件大小", fileSizeText)
                row("画幅设置", node?.aspectRatio ?? "-")
                row("来源", node?.localResultFile != nil
                    ? "本地处理产物" : "渠道生成")
            }
            .background(Theme.card).cornerRadius(14)
            PrimaryButton(title: "加入时间线",
                          icon: "timeline.selection") {
                onAddToTimeline()
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundColor(Theme.muted)
            Spacer()
            Text(value).foregroundColor(.white)
        }
        .font(.subheadline)
        .padding(.horizontal, 14).padding(.vertical, 11)
    }
}
