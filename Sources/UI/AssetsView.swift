import SwiftUI
import AVKit
import Photos

struct AssetItem: Identifiable {
    var id: UUID { node.id }
    var projectName: String
    var node: CanvasNode
}

struct AssetsView: View {
    @EnvironmentObject var store: AppStore
    @State private var filter: NodeKind? = nil
    @State private var currentOnly = true
    @State private var selected: AssetItem? = nil

    private var assets: [AssetItem] {
        let scope = currentOnly ? store.projects.filter { $0.id == store.currentProject?.id }
                                : store.projects
        return scope.flatMap { p in
            p.nodes.filter {
                (($0.kind == .image || $0.kind == .video) && $0.resultURL != nil)
                    || ($0.kind == .audio && $0.audioFile != nil)
            }
                .map { AssetItem(projectName: p.name, node: $0) }
        }
        .filter { filter == nil || $0.node.kind == filter }
        .sorted { $0.node.createdAt > $1.node.createdAt }
    }
    private let cols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10),
                        GridItem(.flexible(), spacing: 10)]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    scopeChip("当前项目", active: currentOnly) { currentOnly = true }
                    scopeChip("全部项目", active: !currentOnly) { currentOnly = false }
                    Spacer()
                    Text(store.currentProject?.name ?? "").font(.caption)
                        .foregroundColor(Theme.muted).lineLimit(1)
                }
                .padding(.horizontal, 14).padding(.top, 12)
                Picker("类型", selection: $filter) {
                    Text("全部").tag(NodeKind?.none)
                    Text("图片").tag(NodeKind?.some(.image))
                    Text("视频").tag(NodeKind?.some(.video))
                    Text("音频").tag(NodeKind?.some(.audio))
                }
                .pickerStyle(.segmented)
                .padding(14)
                if assets.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "photo.stack").font(.largeTitle)
                        Text(currentOnly ? "当前项目还没有生成好的素材\n去画布点「生成」，成品会出现在这里"
                                     : "还没有生成好的素材\n去画布点「生成」，成品会出现在这里")
                            .multilineTextAlignment(.center).font(.subheadline)
                    }
                    .foregroundColor(Theme.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: cols, spacing: 10) {
                            ForEach(assets) { asset in
                                thumb(asset).onTapGesture { selected = asset }
                            }
                        }
                        .padding(.horizontal, 14).padding(.bottom, 96)
                    }
                }
            }
            .background(Theme.bg)
            .navigationTitle("资产")
            .sheet(item: $selected) { asset in
                AssetDetailView(asset: asset)
            }
        }
    }

    private func scopeChip(_ label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.subheadline).fontWeight(active ? .semibold : .regular)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(active ? Theme.accent : Theme.card)
                .foregroundColor(.white).cornerRadius(999)
        }
    }

    private func thumb(_ asset: AssetItem) -> some View {
        ZStack(alignment: .bottomLeading) {
            Rectangle().fill(Theme.card)
            if asset.node.kind == .image, let s = asset.node.resultURL, let url = URL(string: s) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                    else { Image(systemName: "photo").foregroundColor(Theme.muted) }
                }
            } else {
                VStack(spacing: 6) {
                    Image(systemName: asset.node.kind == .audio
                          ? "waveform" : "play.circle.fill")
                        .font(.title).foregroundColor(Theme.accent)
                    Text(asset.node.title).font(.caption2).lineLimit(2)
                        .multilineTextAlignment(.center).padding(.horizontal, 6)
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
        }
        .aspectRatio(0.75, contentMode: .fit)
        .cornerRadius(12).clipped()
    }
}

struct AssetDetailView: View {
    var asset: AssetItem
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    @StateObject private var playback = AudioPlayback()
    @State private var saving = false
    @State private var notice: String? = nil

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if asset.node.kind == .audio, let file = asset.node.audioFile {
                    Image(systemName: "waveform").font(.system(size: 64))
                        .foregroundColor(Theme.accent)
                        .padding(.top, 40)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(asset.node.title).font(.headline)
                        Text("\(asset.projectName) · \(asset.node.voice) · \(asset.node.emotion)")
                            .font(.subheadline).foregroundColor(Theme.muted)
                        if !asset.node.prompt.isEmpty {
                            Text(asset.node.prompt).font(.subheadline)
                                .foregroundColor(Theme.muted).lineLimit(4)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 12) {
                        PrimaryButton(
                            title: playback.playingKey == asset.node.id.uuidString
                                ? "停止" : "播放",
                            icon: playback.playingKey == asset.node.id.uuidString
                                ? "stop.circle.fill" : "play.circle.fill") {
                            playback.toggle(
                                url: store.refsDir.appendingPathComponent(file),
                                key: asset.node.id.uuidString)
                        }
                        ShareLink(item: store.refsDir.appendingPathComponent(file)) {
                            Label("分享 / 保存", systemImage: "square.and.arrow.up")
                                .fontWeight(.semibold)
                                .frame(maxWidth: .infinity).padding(.vertical, 13)
                                .background(Theme.card).foregroundColor(.white).cornerRadius(14)
                        }
                    }
                } else if let s = asset.node.resultURL, let url = URL(string: s) {
                    if asset.node.kind == .image {
                        AsyncImage(url: url) { phase in
                            if let image = phase.image {
                                image.resizable().scaledToFit()
                            } else { ProgressView() }
                        }
                        .frame(maxHeight: 520)
                    } else {
                        VideoPlayer(player: AVPlayer(url: url)).frame(height: 480)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(asset.node.title).font(.headline)
                        Text("\(asset.projectName) · \(asset.node.aspectRatio)")
                            .font(.subheadline).foregroundColor(Theme.muted)
                        if !asset.node.prompt.isEmpty {
                            Text(asset.node.prompt).font(.subheadline)
                                .foregroundColor(Theme.muted).lineLimit(4)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 12) {
                        PrimaryButton(title: "保存到相册", icon: "square.and.arrow.down",
                                      busy: saving) { save(url: url) }
                        ShareLink(item: url) {
                            Label("分享", systemImage: "square.and.arrow.up")
                                .fontWeight(.semibold)
                                .frame(maxWidth: .infinity).padding(.vertical, 13)
                                .background(Theme.card).foregroundColor(.white).cornerRadius(14)
                        }
                    }
                    if let notice {
                        Text(notice).font(.subheadline).foregroundColor(Theme.accent)
                    }
                }
                Spacer()
            }
            .padding(16)
            .background(Theme.bg)
            .navigationTitle(asset.node.kind.label)
            .navigationBarTitleDisplayMode(.inline)
            .onDisappear { playback.stop() }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func save(url: URL) {
        saving = true; notice = nil
        Task {
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                if asset.node.kind == .image {
                    guard let image = UIImage(data: data) else {
                        throw APIError(message: "图片下载下来不是有效图片")
                    }
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetChangeRequest.creationRequestForAsset(from: image)
                    }
                } else {
                    let tmp = FileManager.default.temporaryDirectory
                        .appendingPathComponent("beeftv-\(UUID().uuidString).mp4")
                    try data.write(to: tmp)
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: tmp)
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
