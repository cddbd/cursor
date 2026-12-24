import SwiftUI
import AVKit
import Photos

struct AssetItem: Identifiable {
    /// Node id + result key, so count>1 extras and local tool
    /// outputs are separate assets.
    var id: String { "\(node.id.uuidString)-\(resultKey)" }
    var projectID: UUID
    var projectName: String
    var node: CanvasNode
    /// "local" for localResultFile, else index into allResultURLs,
    /// "audio" for audioFile.
    var resultKey: String = "0"
    var isLocal: Bool { resultKey == "local" }
    var isHistory: Bool { resultKey.hasPrefix("history-") }
    var historyIndex: Int? {
        isHistory ? Int(resultKey.dropFirst("history-".count)) : nil
    }
    var resultIndex: Int { Int(resultKey) ?? 0 }
    var remoteURL: String? {
        if let historyIndex {
            return node.historyURLs.indices.contains(historyIndex)
                ? node.historyURLs[historyIndex] : nil
        }
        let urls = node.allResultURLs
        return urls.indices.contains(resultIndex) ? urls[resultIndex] : nil
    }
    func displayURL(refsDir: URL) -> URL? {
        if isLocal, let file = node.localResultFile {
            return refsDir.appendingPathComponent(file)
        }
        if node.kind == .audio, let file = node.audioFile {
            return refsDir.appendingPathComponent(file)
        }
        if let remoteURL { return URL(string: remoteURL) }
        return nil
    }
    var title: String {
        if isHistory {
            let ordinal = node.historyURLs.count - (historyIndex ?? 0)
            return "\(node.title) · 历史版本\(ordinal)"
        }
        if isLocal { return "\(node.title) · 本地处理" }
        if resultIndex > 0 { return "\(node.title) · 第\(resultIndex + 1)张" }
        return node.title
    }
}

struct AssetsView: View {
    @EnvironmentObject var store: AppStore
    var openProject: (UUID) -> Void = { _ in }
    @State private var filter: NodeKind? = nil
    @State private var currentOnly = true
    @State private var favoritesOnly = false
    @State private var search = ""
    @State private var sort = "newest"      // newest / oldest / title
    @State private var groupByProject = false
    @State private var selected: AssetItem? = nil
    @State private var multiSelect = false
    @State private var selectedIDs: Set<String> = []
    @State private var notice: String? = nil
    @State private var busy = false
    @State private var shareItems: [Any]? = nil
    @State private var showDeleteConfirm = false
    @State private var subjectProjectID: UUID? = nil

    private var assets: [AssetItem] {
        let scope = currentOnly
            ? store.projects.filter { $0.id == store.currentProject?.id }
            : store.projects
        var list = scope.flatMap { project in
            project.nodes.flatMap { node -> [AssetItem] in
                if node.kind == .audio {
                    return node.audioFile != nil
                        ? [AssetItem(projectID: project.id,
                                     projectName: project.name,
                                     node: node, resultKey: "audio")]
                        : []
                }
                guard node.kind == .image || node.kind == .video
                else { return [] }
                var items: [AssetItem] = []
                if node.localResultFile != nil {
                    items.append(AssetItem(
                        projectID: project.id,
                        projectName: project.name,
                        node: node, resultKey: "local"))
                }
                items += node.allResultURLs.indices.map { index in
                    AssetItem(projectID: project.id,
                              projectName: project.name,
                              node: node, resultKey: String(index))
                }
                // 生成历史 is part of the library (desktop parity),
                // labelled as history, not passed off as current.
                items += node.historyURLs.indices.map { index in
                    AssetItem(projectID: project.id,
                              projectName: project.name,
                              node: node,
                              resultKey: "history-\(index)")
                }
                return items
            }
        }
        if let filter {
            list = list.filter { $0.node.kind == filter }
        }
        if favoritesOnly {
            list = list.filter { $0.node.favorite }
        }
        let query = search.trimmingCharacters(in: .whitespaces)
            .lowercased()
        if !query.isEmpty {
            list = list.filter {
                $0.node.title.lowercased().contains(query)
                    || $0.node.prompt.lowercased().contains(query)
                    || $0.projectName.lowercased().contains(query)
            }
        }
        switch sort {
        case "oldest":
            list.sort {
                (($0.node.genAt ?? $0.node.createdAt), $0.id)
                    < (($1.node.genAt ?? $1.node.createdAt), $1.id)
            }
        case "title":
            list.sort { ($0.title, $0.id) < ($1.title, $1.id) }
        default:
            list.sort {
                let d0 = $0.node.genAt ?? $0.node.createdAt
                let d1 = $1.node.genAt ?? $1.node.createdAt
                if d0 != d1 {
                    return d0 > d1
                }
                return $0.id < $1.id
            }
        }
        return list
    }

    private struct AssetGroup: Identifiable {
        var projectID: UUID
        var project: String
        var items: [AssetItem]
        var id: UUID { projectID }
    }

    private var groupedAssets: [AssetGroup] {
        // Keyed by project id: two projects sharing a name must not
        // merge into one group with a wrong count.
        var order: [UUID] = []
        var groups: [UUID: [AssetItem]] = [:]
        var names: [UUID: String] = [:]
        for asset in assets {
            if groups[asset.projectID] == nil {
                order.append(asset.projectID)
                names[asset.projectID] = asset.projectName
            }
            groups[asset.projectID, default: []].append(asset)
        }
        return order.map {
            AssetGroup(projectID: $0, project: names[$0] ?? "",
                       items: groups[$0] ?? [])
        }
    }

    private var allSubjects: [(project: Project, card: SubjectCard)] {
        store.projects.flatMap { project in
            project.subjects.map { (project, $0) }
        }
    }

    private let cols = [GridItem(.flexible(), spacing: 10),
                        GridItem(.flexible(), spacing: 10),
                        GridItem(.flexible(), spacing: 10)]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                controls
                if let notice {
                    Text(notice).font(.caption)
                        .foregroundColor(Theme.accent)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14).padding(.bottom, 6)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if !allSubjects.isEmpty && search.isEmpty
                            && filter == nil && !favoritesOnly {
                            subjectSection
                        }
                        if !assets.isEmpty {
                            Text("共 \(assets.count) 个素材"
                                 + (currentOnly ? "（当前项目）" : "（全部项目）")
                                 + (favoritesOnly ? " · 仅收藏" : ""))
                                .font(.caption).foregroundColor(Theme.muted)
                        }
                        if assets.isEmpty {
                            emptyState
                        } else if groupByProject {
                            ForEach(groupedAssets) { group in
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("\(group.project)（\(group.items.count)）")
                                        .font(.headline)
                                        .foregroundColor(.white)
                                    grid(group.items)
                                }
                            }
                        } else {
                            grid(assets)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, multiSelect ? 120 : 96)
                }
                .scrollDismissesKeyboard(.immediately)
                if multiSelect {
                    multiSelectBar
                }
            }
            .background(Theme.bg)
            .navigationTitle("资产")
            .searchable(text: $search, prompt: "搜索标题 / 提示词 / 项目")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(multiSelect ? "完成" : "多选") {
                        multiSelect.toggle()
                        if !multiSelect { selectedIDs = [] }
                    }
                    .foregroundColor(Theme.accent)
                }
            }
            .sheet(item: $selected) { asset in
                AssetDetailView(asset: asset, openProject: openProject)
                    .environmentObject(store)
            }
            .sheet(isPresented: Binding(
                get: { shareItems != nil },
                set: { if !$0 { shareItems = nil } })) {
                if let shareItems {
                    ShareSheet(items: shareItems)
                }
            }
            .sheet(item: Binding(
                get: { subjectProjectID.map { SubjectSheetID(id: $0) } },
                set: { subjectProjectID = $0?.id })) { item in
                SubjectLibraryView(projectID: item.id)
                    .environmentObject(store)
            }
            .confirmationDialog(
                "删除选中的 \(selectedIDs.count) 个素材结果？节点本身保留。",
                isPresented: $showDeleteConfirm,
                titleVisibility: .visible) {
                Button("删除结果", role: .destructive) {
                    deleteSelected()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private struct SubjectSheetID: Identifiable { var id: UUID }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                scopeChip("当前项目", active: currentOnly) {
                    currentOnly = true
                }
                scopeChip("全部项目", active: !currentOnly) {
                    currentOnly = false
                }
                scopeChip("收藏", active: favoritesOnly) {
                    favoritesOnly.toggle()
                }
                Spacer()
                Menu {
                    Picker("排序", selection: $sort) {
                        Text("最新").tag("newest")
                        Text("最早").tag("oldest")
                        Text("标题").tag("title")
                    }
                    Toggle("按项目分组", isOn: $groupByProject)
                } label: {
                    Label("排序", systemImage: "arrow.up.arrow.down")
                        .font(.subheadline).foregroundColor(Theme.accent)
                }
            }
            Picker("类型", selection: $filter) {
                Text("全部").tag(NodeKind?.none)
                Text("图片").tag(NodeKind?.some(.image))
                Text("视频").tag(NodeKind?.some(.video))
                Text("音频").tag(NodeKind?.some(.audio))
            }
            .pickerStyle(.segmented)
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 10)
    }

    private var subjectSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("主体卡（全部项目）").font(.headline)
                .foregroundColor(.white)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(allSubjects, id: \.card.id) { entry in
                        Button {
                            subjectProjectID = entry.project.id
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                if let file = entry.card.refFiles.first {
                                    AsyncImage(url: store.refsDir
                                        .appendingPathComponent(file)) {
                                        phase in
                                        if let image = phase.image {
                                            image.resizable()
                                                .scaledToFill()
                                        } else {
                                            Image(systemName:
                                                "person.crop.rectangle")
                                                .foregroundColor(Theme.muted)
                                        }
                                    }
                                    .frame(width: 92, height: 92)
                                    .cornerRadius(12).clipped()
                                } else {
                                    Image(systemName:
                                        "person.crop.rectangle")
                                        .font(.title)
                                        .foregroundColor(Theme.accent)
                                        .frame(width: 92, height: 92)
                                        .background(Theme.card)
                                        .cornerRadius(12)
                                }
                                Text("@\(entry.card.name)")
                                    .font(.caption).fontWeight(.semibold)
                                    .foregroundColor(.white).lineLimit(1)
                                Text("\(entry.card.kind) · \(entry.project.name)")
                                    .font(.caption2)
                                    .foregroundColor(Theme.muted)
                                    .lineLimit(1)
                            }
                            .frame(width: 92, alignment: .leading)
                        }
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.stack").font(.largeTitle)
            Text(emptyMessage)
                .multilineTextAlignment(.center).font(.subheadline)
        }
        .foregroundColor(Theme.muted)
        .frame(maxWidth: .infinity).padding(.top, 70)
    }

    private var emptyMessage: String {
        if !search.trimmingCharacters(in: .whitespaces).isEmpty {
            return "没有匹配「\(search)」的素材"
        }
        if favoritesOnly {
            return "还没有收藏的素材\n点素材右上角星标收藏"
        }
        if filter != nil {
            return "这个类型下还没有素材\n换个类型或去画布生成"
        }
        return currentOnly
            ? "当前项目还没有生成好的素材\n去画布点「生成」，成品会出现在这里"
            : "还没有生成好的素材\n去画布点「生成」，成品会出现在这里"
    }

    private func grid(_ items: [AssetItem]) -> some View {
        LazyVGrid(columns: cols, spacing: 10) {
            ForEach(items) { asset in
                thumb(asset).onTapGesture {
                    if multiSelect {
                        if selectedIDs.contains(asset.id) {
                            selectedIDs.remove(asset.id)
                        } else {
                            selectedIDs.insert(asset.id)
                        }
                    } else {
                        selected = asset
                    }
                }
            }
        }
    }

    private var multiSelectBar: some View {
        HStack(spacing: 14) {
            Text("已选 \(selectedIDs.count)")
                .font(.subheadline).fontWeight(.semibold)
                .foregroundColor(.white)
            Spacer()
            Button("存相册") { Task { await saveSelectedToPhotos() } }
                .disabled(selectedIDs.isEmpty || busy)
            Button("分享") { shareSelected() }
                .disabled(selectedIDs.isEmpty)
            Button("删除", role: .destructive) {
                showDeleteConfirm = true
            }
            .disabled(selectedIDs.isEmpty)
        }
        .font(.subheadline).foregroundColor(Theme.accent)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Theme.card)
    }

    private func scopeChip(_ label: String, active: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.subheadline)
                .fontWeight(active ? .semibold : .regular)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(active ? Theme.accent : Theme.card)
                .foregroundColor(.white).cornerRadius(999)
        }
    }

    private func thumb(_ asset: AssetItem) -> some View {
        ZStack(alignment: .bottomLeading) {
            Rectangle().fill(Theme.card)
            if asset.node.kind == .image,
               let url = asset.displayURL(refsDir: store.refsDir) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else if phase.error != nil {
                        VStack(spacing: 4) {
                            Image(systemName: "photo.badge.exclamationmark")
                            Text("加载失败\n链接可能已过期")
                                .font(.caption2)
                                .multilineTextAlignment(.center)
                        }
                        .foregroundColor(Theme.muted)
                    } else {
                        Image(systemName: "photo")
                            .foregroundColor(Theme.muted)
                    }
                }
            } else {
                VStack(spacing: 6) {
                    Image(systemName: asset.node.kind == .audio
                          ? "waveform" : "play.circle.fill")
                        .font(.title).foregroundColor(Theme.accent)
                    Text(asset.title).font(.caption2).lineLimit(2)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 6)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack(spacing: 4) {
                Image(systemName: asset.node.kind.icon)
                Text(asset.projectName).lineLimit(1)
            }
            .font(.caption2).foregroundColor(.white)
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(Color.black.opacity(0.55)).cornerRadius(8)
            .padding(6)
            VStack {
                HStack {
                    if multiSelect {
                        Image(systemName: selectedIDs.contains(asset.id)
                              ? "checkmark.circle.fill" : "circle")
                            .foregroundColor(selectedIDs.contains(asset.id)
                                             ? Theme.accent : .white)
                            .background(Circle()
                                .fill(Color.black.opacity(0.4)))
                    }
                    Spacer()
                    Button {
                        store.updateNode(projectID: asset.projectID,
                                         nodeID: asset.node.id) {
                            $0.favorite.toggle()
                        }
                    } label: {
                        Image(systemName: asset.node.favorite
                              ? "star.fill" : "star")
                            .foregroundColor(asset.node.favorite
                                             ? .yellow : .white)
                            .padding(6)
                            .background(Circle()
                                .fill(Color.black.opacity(0.45)))
                    }
                }
                Spacer()
            }
            .padding(6)
        }
        .aspectRatio(0.75, contentMode: .fit)
        .cornerRadius(12).clipped()
        .overlay(RoundedRectangle(cornerRadius: 12)
            .stroke(selectedIDs.contains(asset.id)
                    ? Theme.accent : Color.clear, lineWidth: 2))
    }

    // MARK: Batch actions

    private var selectedAssets: [AssetItem] {
        assets.filter { selectedIDs.contains($0.id) }
    }

    private func shareSelected() {
        let urls = selectedAssets.compactMap {
            $0.displayURL(refsDir: store.refsDir)
        }
        if !urls.isEmpty { shareItems = urls }
    }

    /// Download with HTTP status check: an expired result URL
    /// returns an error page, which must not be fed to Photos as
    /// if it were media.
    static func downloadChecked(_ url: URL) async throws -> Data {
        if url.isFileURL { return try Data(contentsOf: url) }
        let (data, resp) = try await URLSession.shared.data(from: url)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw APIError(message: "下载失败（HTTP \(code)），结果链接可能已过期")
        }
        return data
    }

    private func saveSelectedToPhotos() async {
        busy = true
        var saved = 0
        var skipped = 0
        for asset in selectedAssets {
            guard asset.node.kind == .image
                    || asset.node.kind == .video,
                  let url = asset.displayURL(refsDir: store.refsDir)
            else {
                skipped += 1
                continue
            }
            do {
                let data = try await Self.downloadChecked(url)
                if asset.node.kind == .image {
                    guard let image = UIImage(data: data) else {
                        skipped += 1
                        continue
                    }
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetChangeRequest
                            .creationRequestForAsset(from: image)
                    }
                } else {
                    let tmp = FileManager.default.temporaryDirectory
                        .appendingPathComponent(
                            "beeftv-\(UUID().uuidString).mp4")
                    try data.write(to: tmp)
                    defer { try? FileManager.default.removeItem(at: tmp) }
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetChangeRequest
                            .creationRequestForAssetFromVideo(
                                atFileURL: tmp)
                    }
                }
                saved += 1
            } catch {
                skipped += 1
            }
        }
        notice = "已保存 \(saved) 个到相册"
            + (skipped > 0
               ? "，\(skipped) 个跳过（音频不能存相册，或链接已过期/下载失败）"
               : "")
        busy = false
    }

    /// Delete results only; nodes (and prompts) stay on the canvas.
    /// Local files are removed from refs when nothing else
    /// references them, so deleted media does not linger on disk.
    private func deleteSelected() {
        var deleted = 0
        var orphanFiles: [String] = []
        // Result/history indices shift as items are removed (and
        // deleting the primary promotes an extra), so delete
        // higher indices first per node within each group.
        func rank(_ asset: AssetItem) -> (String, Int, Int) {
            if let historyIndex = asset.historyIndex {
                return (asset.node.id.uuidString, 0, -historyIndex)
            }
            if Int(asset.resultKey) != nil {
                return (asset.node.id.uuidString, 1, -asset.resultIndex)
            }
            return (asset.node.id.uuidString, 2, 0)
        }
        let ordered = selectedAssets.sorted { rank($0) < rank($1) }
        for asset in ordered {
            guard let current = store.node(
                projectID: asset.projectID, nodeID: asset.node.id)
            else { continue }
            let outcome = AssetLogic.deletingResult(
                from: current, resultKey: asset.resultKey)
            guard outcome.removed else { continue }
            deleted += 1
            if let file = outcome.orphanFile {
                orphanFiles.append(file)
            }
            store.updateNode(projectID: asset.projectID,
                             nodeID: asset.node.id) { node in
                node = outcome.node
            }
        }
        for file in orphanFiles
        where !AssetLogic.fileStillReferenced(
            file, projects: store.projects) {
            try? FileManager.default.removeItem(
                at: store.refsDir.appendingPathComponent(file))
        }
        notice = "已删除 \(deleted) 个素材结果（节点保留）"
        selectedIDs = []
        multiSelect = false
    }
}

struct AssetDetailView: View {
    var asset: AssetItem
    var openProject: (UUID) -> Void = { _ in }
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    @StateObject private var playback = AudioPlayback()
    @State private var saving = false
    @State private var notice: String? = nil
    @State private var showMediaTools = false
    @State private var showRegenConfirm = false

    private var liveNode: CanvasNode {
        store.node(projectID: asset.projectID, nodeID: asset.node.id)
            ?? asset.node
    }

    private var modelText: String {
        // Real provenance recorded at submit (2.1.0+). Older
        // results have none: say so, never present the currently
        // selected channel/model as the generation source.
        if let source = liveNode.genSourceText {
            return source
        }
        let channel = store.activeChannel
        let model: String
        switch asset.node.kind {
        case .image: model = store.imageModel
        case .video: model = store.videoModel
        case .audio: model = store.audioModel.isEmpty
            ? "本机语音合成" : store.audioModel
        default: model = store.textModel
        }
        return "\(model)（当前渠道：\(channel?.name ?? "未配置")，生成时模型未记录）"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    media
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(asset.title).font(.headline)
                                .foregroundColor(.white)
                            Spacer()
                            Button {
                                store.updateNode(
                                    projectID: asset.projectID,
                                    nodeID: asset.node.id) {
                                    $0.favorite.toggle()
                                }
                            } label: {
                                Image(systemName: liveNode.favorite
                                      ? "star.fill" : "star")
                                    .foregroundColor(liveNode.favorite
                                                     ? .yellow
                                                     : Theme.muted)
                                    .font(.title3)
                            }
                        }
                        infoRow("项目", asset.projectName)
                        infoRow("节点", "\(asset.node.title)（\(asset.node.kind.label)）")
                        infoRow(liveNode.genSourceText == nil
                                ? "当前模型" : "生成来源", modelText)
                        if let genAt = liveNode.genAt {
                            infoRow("生成时间", genAt.formatted(
                                date: .abbreviated, time: .shortened))
                        }
                        infoRow("创建时间", asset.node.createdAt.formatted(
                            date: .abbreviated, time: .shortened))
                        if asset.node.kind == .image
                            || asset.node.kind == .video {
                            infoRow("画幅", asset.node.aspectRatio)
                        }
                        if !asset.node.prompt.isEmpty {
                            Text("提示词").font(.caption)
                                .foregroundColor(Theme.muted)
                            Text(asset.node.prompt).font(.subheadline)
                                .foregroundColor(.white)
                        }
                    }
                    actions
                    if let notice {
                        Text(notice).font(.subheadline)
                            .foregroundColor(Theme.accent)
                    }
                }
                .padding(16)
            }
            .background(Theme.bg)
            .navigationTitle(asset.node.kind.label)
            .navigationBarTitleDisplayMode(.inline)
            .onDisappear { playback.stop() }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showMediaTools) {
                MediaToolsView(projectID: asset.projectID,
                               nodeID: asset.node.id)
                    .environmentObject(store)
            }
            .confirmationDialog(
                "重新生成会再次提交到渠道，可能再次计费。原结果会进生成历史。",
                isPresented: $showRegenConfirm,
                titleVisibility: .visible) {
                Button("重新生成") {
                    store.generate(projectID: asset.projectID,
                                   nodeID: asset.node.id)
                    notice = "已开始重新生成（原结果进生成历史）"
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    @ViewBuilder
    private var media: some View {
        if asset.node.kind == .audio, let file = asset.node.audioFile {
            VStack(spacing: 14) {
                Image(systemName: "waveform").font(.system(size: 64))
                    .foregroundColor(Theme.accent)
                Text("\(asset.node.voice) · \(asset.node.emotion)")
                    .font(.subheadline).foregroundColor(Theme.muted)
            }
            .frame(maxWidth: .infinity).padding(.top, 24)
        } else if let url = asset.displayURL(refsDir: store.refsDir) {
            if asset.node.kind == .image {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFit()
                    } else if phase.error != nil {
                        VStack(spacing: 8) {
                            Image(systemName: "photo.badge.exclamationmark")
                                .font(.largeTitle)
                            Text("图片加载失败，结果链接可能已过期。\n重新生成会再次提交并可能再次计费。")
                                .multilineTextAlignment(.center)
                                .font(.subheadline)
                        }
                        .foregroundColor(Theme.muted)
                        .frame(maxWidth: .infinity).padding(.vertical, 40)
                    } else { ProgressView() }
                }
                .frame(maxWidth: .infinity, maxHeight: 460)
                .cornerRadius(14)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    VideoPlayer(player: AVPlayer(url: url))
                        .frame(height: 440).cornerRadius(14)
                    if !url.isFileURL {
                        Text("远程结果链接：若一直黑屏/转圈，多半是链接已过期，可重新生成（会再次提交并可能再次计费）。")
                            .font(.caption).foregroundColor(Theme.muted)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        VStack(spacing: 10) {
            if asset.node.kind == .audio, let file = asset.node.audioFile {
                HStack(spacing: 12) {
                    PrimaryButton(
                        title: playback.playingKey
                            == asset.node.id.uuidString ? "停止" : "播放",
                        icon: playback.playingKey
                            == asset.node.id.uuidString
                            ? "stop.circle.fill" : "play.circle.fill") {
                        playback.toggle(
                            url: store.refsDir.appendingPathComponent(file),
                            key: asset.node.id.uuidString)
                    }
                    ShareLink(item: store.refsDir
                        .appendingPathComponent(file)) {
                        shareLabel("分享 / 保存")
                    }
                }
            } else if let url = asset.displayURL(refsDir: store.refsDir) {
                HStack(spacing: 12) {
                    PrimaryButton(title: "保存到相册",
                                  icon: "square.and.arrow.down",
                                  busy: saving) { save(url: url) }
                    ShareLink(item: url) { shareLabel("分享") }
                }
            }
            HStack(spacing: 12) {
                Button {
                    store.currentProjectID = asset.projectID
                    store.requestCanvasFocus(ids: [asset.node.id])
                    dismiss()
                    openProject(asset.projectID)
                } label: {
                    Label("打开节点", systemImage: "square.grid.3x3")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity).padding(.vertical, 13)
                        .background(Theme.card).foregroundColor(.white)
                        .cornerRadius(14)
                }
                if asset.node.kind == .image
                    || asset.node.kind == .video {
                    Button { showMediaTools = true } label: {
                        Label("媒体工具", systemImage: "wand.and.rays")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(Theme.card)
                            .foregroundColor(.white).cornerRadius(14)
                    }
                }
            }
            HStack(spacing: 12) {
                Button {
                    UIPasteboard.general.string = asset.node.prompt
                    notice = "提示词已复制"
                } label: {
                    Label("复制提示词", systemImage: "doc.on.doc")
                        .font(.subheadline).foregroundColor(Theme.accent)
                }
                if asset.node.kind.isGeneratable {
                    Button {
                        store.generate(projectID: asset.projectID,
                                       nodeID: asset.node.id)
                        notice = "已开始重新生成（原结果进生成历史）"
                    } label: {
                        Label("重新生成", systemImage: "arrow.clockwise")
                            .font(.subheadline)
                            .foregroundColor(Theme.accent)
                    }
                }
                if asset.node.kind == .image {
                    Button {
                        Task {
                            if let card = await store.saveNodeAsSubject(
                                projectID: asset.projectID,
                                nodeID: asset.node.id) {
                                notice = "已存为主体卡 @\(card.name)"
                            } else {
                                notice = "存主体卡失败：节点没有可用图片"
                            }
                        }
                    } label: {
                        Label("存为主体卡",
                              systemImage: "person.crop.rectangle")
                            .font(.subheadline)
                            .foregroundColor(Theme.accent)
                    }
                }
                Spacer()
            }
        }
    }

    private func shareLabel(_ text: String) -> some View {
        Label(text, systemImage: "square.and.arrow.up")
            .fontWeight(.semibold)
            .frame(maxWidth: .infinity).padding(.vertical, 13)
            .background(Theme.card).foregroundColor(.white)
            .cornerRadius(14)
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(label).font(.caption).foregroundColor(Theme.muted)
                .frame(width: 64, alignment: .leading)
            Text(value).font(.subheadline).foregroundColor(.white)
            Spacer()
        }
    }

    private func save(url: URL) {
        saving = true
        notice = nil
        Task {
            do {
                let data = try await AssetsView.downloadChecked(url)
                if asset.node.kind == .image {
                    guard let image = UIImage(data: data) else {
                        throw APIError(message: "图片下载下来不是有效图片")
                    }
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetChangeRequest
                            .creationRequestForAsset(from: image)
                    }
                } else {
                    let tmp = FileManager.default.temporaryDirectory
                        .appendingPathComponent(
                            "beeftv-\(UUID().uuidString).mp4")
                    try data.write(to: tmp)
                    defer { try? FileManager.default.removeItem(at: tmp) }
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetChangeRequest
                            .creationRequestForAssetFromVideo(
                                atFileURL: tmp)
                    }
                }
                notice = "已保存到相册"
            } catch {
                notice = "保存失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            }
            saving = false
        }
    }
}
