import SwiftUI
import AVKit
import Photos

/// Phase 3 timeline editor: preview player (composition rebuilt
/// debounced from the doc), ruler + multi-track clips with
/// drag/snap/trim, inspector (split/ripple/speed/volume/fades/
/// transition), rough cut, dialogue subtitles, MP4/SRT/FCPXML export.
struct TimelineView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    var projectID: UUID

    @StateObject private var box = TimelinePlayerBox()
    @State private var pixelsPerSecond: Double = 28
    @State private var selectedClipID: UUID? = nil
    @State private var showExport = false
    @State private var confirmRoughCut = false
    @State private var notice: String? = nil
    @State private var buildingPreview = false
    @State private var previewWarning: String? = nil
    @State private var rebuildTask: Task<Void, Never>? = nil
    @State private var dragSnapshot: [UUID: TimelineClip] = [:]
    @State private var textEditClipID: UUID? = nil
    @State private var textEditValue = ""
    @State private var showTextEditor = false
    @State private var shareURL: URL? = nil
    @State private var savingToPhotos = false
    @State private var transcribing = false
    @State private var rebuildGeneration = 0
    @State private var exportNotice: String? = nil

    private var project: Project? { store.project(id: projectID) }
    private var doc: TimelineDoc { project?.timeline ?? .default }
    private var selectedClip: TimelineClip? {
        selectedClipID.flatMap { doc.clip(id: $0) }
    }
    private var selectedTrack: TimelineTrack? {
        selectedClip.flatMap { doc.track(id: $0.trackID) }
    }
    private var contentWidth: CGFloat {
        CGFloat(max(doc.duration, 12)) * CGFloat(pixelsPerSecond) + 120
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if project == nil {
                    VStack(spacing: 10) {
                        Image(systemName: "trash")
                            .font(.largeTitle).foregroundColor(Theme.muted)
                        Text("这个项目已被删除").font(.headline)
                            .foregroundColor(.white)
                        Button("关闭") { dismiss() }
                            .foregroundColor(Theme.accent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                preview
                transport
                Divider().background(Theme.cardBorder)
                editBar
                let issues = TimelineOps.validate(doc)
                if !issues.isEmpty {
                    Text("⚠ " + issues.joined(separator: "；")
                         + "（重叠片段导出时后开始的盖住先开始的）")
                        .font(.caption).foregroundColor(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(Color.orange.opacity(0.12))
                }
                tracksArea
                if let clip = selectedClip {
                    Divider().background(Theme.cardBorder)
                    inspector(clip)
                }
                }
            }
            .background(Theme.bg)
            .navigationTitle("时间线 · \(project?.name ?? "")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        showExport = true
                    } label: {
                        Label("导出", systemImage: "square.and.arrow.up")
                            .fontWeight(.semibold)
                    }
                    .foregroundColor(Theme.accent)
                }
            }
            .onAppear { scheduleRebuild(immediate: true) }
            .onDisappear {
                box.player.pause()
                box.isPlaying = false
                rebuildTask?.cancel()
            }
            .onChange(of: doc) { _ in scheduleRebuild() }
            .sheet(isPresented: $showExport) { exportSheet }
            .sheet(isPresented: $showTextEditor) { textEditorSheet }
            .sheet(item: Binding(
                get: { shareURL.map { ShareItem(url: $0) } },
                set: { shareURL = $0?.url })) { item in
                ShareSheet(items: [item.url])
            }
            .confirmationDialog("一键粗剪会替换现有时间线，继续？",
                                isPresented: $confirmRoughCut,
                                titleVisibility: .visible) {
                Button("替换并粗剪", role: .destructive) { roughCut() }
                Button("取消", role: .cancel) {}
            }
            .alert("提示", isPresented: Binding(
                get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                Button("好") { notice = nil }
            } message: {
                Text(notice ?? "")
            }
        }
        .preferredColorScheme(.dark)
    }

    private struct ShareItem: Identifiable {
        var url: URL
        var id: String { url.path }
    }

    // MARK: Preview + transport

    private var currentSubtitles: [String] {
        TimelineOps.burnInClips(doc)
            .filter { box.playhead >= $0.start && box.playhead < $0.end }
            .map { $0.text }
    }

    private var preview: some View {
        ZStack(alignment: .bottom) {
            Color.black
            if doc.clipCount == 0 {
                VStack(spacing: 10) {
                    Image(systemName: "timeline.selection")
                        .font(.largeTitle).foregroundColor(Theme.muted)
                    Text("时间线是空的").font(.headline).foregroundColor(.white)
                    Text("一键粗剪把分镜镜头拼进来\n或从「添加」里把节点加入时间线")
                        .multilineTextAlignment(.center)
                        .font(.subheadline).foregroundColor(Theme.muted)
                    Button { requestRoughCut() } label: {
                        Label("一键粗剪", systemImage: "scissors")
                            .fontWeight(.semibold)
                            .padding(.horizontal, 18).padding(.vertical, 10)
                            .background(Theme.accent).foregroundColor(.white)
                            .cornerRadius(12)
                    }
                }
                .padding()
            } else {
                VideoPlayer(player: box.player)
                if !currentSubtitles.isEmpty {
                    Text(currentSubtitles.joined(separator: "\n"))
                        .font(.subheadline).fontWeight(.semibold)
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color.black.opacity(0.55))
                        .cornerRadius(8)
                        .padding(.horizontal, 24).padding(.bottom, 14)
                        .allowsHitTesting(false)
                }
                if let previewWarning, currentSubtitles.isEmpty {
                    Text(previewWarning)
                        .font(.caption).foregroundColor(.orange)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color.black.opacity(0.55))
                        .cornerRadius(8)
                        .padding(.horizontal, 24).padding(.bottom, 14)
                        .allowsHitTesting(false)
                }
                if buildingPreview {
                    VStack {
                        HStack(spacing: 6) {
                            ProgressView().tint(.white).scaleEffect(0.8)
                            Text("生成预览…").font(.caption).foregroundColor(.white)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Color.black.opacity(0.55)).cornerRadius(8)
                        Spacer()
                    }
                    .padding(.top, 10)
                }
            }
        }
        .frame(height: 300)
    }

    private var transport: some View {
        HStack(spacing: 12) {
            Button { box.toggle(duration: doc.duration) } label: {
                Image(systemName: box.isPlaying ? "pause.circle.fill"
                      : "play.circle.fill")
                    .font(.title).foregroundColor(Theme.accent)
            }
            .disabled(doc.clipCount == 0)
            Text("\(Self.fmt(box.playhead)) / \(Self.fmt(doc.duration))")
                .font(.caption).monospacedDigit().foregroundColor(.white)
            Slider(value: Binding(
                get: { min(box.playhead, max(doc.duration, 0.1)) },
                set: { box.seek(to: $0) }),
                   in: 0...max(doc.duration, 0.1))
                .tint(Theme.accent)
                .disabled(doc.clipCount == 0)
            Text("\(doc.aspectRatio) · \(doc.fps)fps")
                .font(.caption2).foregroundColor(Theme.muted)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Theme.card)
    }

    static func fmt(_ seconds: Double) -> String {
        let s = max(0, seconds)
        return String(format: "%d:%04.1f", Int(s) / 60,
                      s.truncatingRemainder(dividingBy: 60))
    }

    // MARK: Edit bar

    private var editBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                Button { requestRoughCut() } label: {
                    Label("一键粗剪", systemImage: "scissors")
                }
                Button {
                    let hasDialogue = (project?.nodes ?? [])
                        .filter { $0.kind == .storyboard }
                        .flatMap { $0.shots }
                        .contains {
                            !$0.dialogue.trimmingCharacters(
                                in: .whitespacesAndNewlines).isEmpty
                        }
                    if hasDialogue {
                        store.subtitlesFromDialogue(projectID: projectID)
                        notice = "已从台词生成 \(TimelineOps.subtitleClips(doc).count) 条字幕"
                    } else {
                        notice = "分镜里还没有台词，先在分镜表里写台词（现有字幕未改动）"
                    }
                } label: {
                    Label("从台词生成字幕", systemImage: "captions.bubble")
                }
                Button {
                    autoSubtitles()
                } label: {
                    if transcribing {
                        HStack(spacing: 6) {
                            ProgressView().scaleEffect(0.8)
                            Text("转写中…")
                        }
                    } else {
                        Label("自动字幕（转写人声）",
                              systemImage: "waveform.badge.mic")
                    }
                }
                .disabled(transcribing)
                addMenu
                Menu {
                    ForEach(AspectOption.all, id: \.self) { aspect in
                        Button(aspect) {
                            store.mutateTimeline(projectID: projectID) {
                                var d = $0; d.aspectRatio = aspect; return d
                            }
                        }
                    }
                } label: {
                    Label("画幅 \(doc.aspectRatio)", systemImage: "aspectratio")
                }
                Menu {
                    ForEach([24, 25, 30, 60], id: \.self) { fps in
                        Button("\(fps) fps") {
                            store.mutateTimeline(projectID: projectID) {
                                var d = $0; d.fps = fps; return d
                            }
                        }
                    }
                } label: {
                    Label("帧率", systemImage: "gauge.with.needle")
                }
                HStack(spacing: 6) {
                    Image(systemName: "minus.magnifyingglass")
                        .foregroundColor(Theme.muted)
                    Slider(value: $pixelsPerSecond, in: 10...80)
                        .frame(width: 110).tint(Theme.accent)
                    Image(systemName: "plus.magnifyingglass")
                        .foregroundColor(Theme.muted)
                }
            }
            .font(.subheadline).foregroundColor(Theme.accent)
            .padding(.horizontal, 14).padding(.vertical, 9)
        }
        .background(Theme.bg)
    }

    private var addMenu: some View {
        Menu {
            Section("从节点加入（加到轨道尾）") {
                let nodes = (project?.nodes ?? []).filter {
                    [.video, .image, .audio, .storyboard, .text, .markdown]
                        .contains($0.kind)
                }
                if nodes.isEmpty {
                    Text("还没有可加入的节点")
                }
                ForEach(nodes) { node in
                    Button {
                        if store.addNodeToTimeline(projectID: projectID,
                                                   nodeID: node.id) {
                            notice = "已把「\(node.title)」加入时间线"
                        } else {
                            notice = "「\(node.title)」不能加入时间线"
                        }
                    } label: {
                        Label("\(node.title)（\(node.kind.label)）",
                              systemImage: node.kind.icon)
                    }
                }
            }
            Section("新建片段（在播放头处）") {
                Button { addTextClip(kind: .subtitle) } label: {
                    Label("添加字幕", systemImage: "captions.bubble")
                }
                Button { addTextClip(kind: .text) } label: {
                    Label("添加文本", systemImage: "textformat")
                }
            }
        } label: {
            Label("添加", systemImage: "plus.circle.fill")
        }
    }

    private func addTextClip(kind: TrackKind) {
        var newID: UUID? = nil
        store.mutateTimeline(projectID: projectID) { d in
            var out = d
            if out.firstTrack(kind: kind) == nil {
                out.tracks.append(TimelineTrack(
                    kind: kind, name: kind == .text ? "文本" : "字幕"))
            }
            guard let track = out.firstTrack(kind: kind) else { return out }
            // Land at the playhead, sliding right past overlaps.
            var start = max(0, box.playhead)
            for existing in track.sortedClips
            where start < existing.end && existing.start < start + 3 {
                start = existing.end
            }
            let clip = TimelineClip(
                trackID: track.id,
                title: kind == .text ? "文本" : "字幕",
                start: start, duration: 3,
                text: kind == .text ? "输入文本" : "输入字幕")
            newID = clip.id
            return TimelineOps.addClip(out, clip: clip)
        }
        if let newID {
            selectedClipID = newID
            openTextEditor(clipID: newID)
        }
    }

    private func autoSubtitles() {
        transcribing = true
        Task {
            do {
                notice = try await store.autoSubtitles(
                    projectID: projectID)
            } catch {
                notice = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
            transcribing = false
        }
    }

    private func requestRoughCut() {
        if doc.clipCount > 0 { confirmRoughCut = true } else { roughCut() }
    }
    private func roughCut() {
        store.roughCutTimeline(projectID: projectID)
        selectedClipID = nil
        box.seek(to: 0)
        if doc.clipCount == 0 {
            notice = "没有可粗剪的素材：先建分镜脚本或视频节点"
        } else {
            var placeholders = 0
            for track in doc.tracks
            where track.kind == .video || track.kind == .audio {
                for clip in track.clips
                where clip.sourceURL == nil && clip.sourceFile == nil {
                    placeholders += 1
                }
            }
            notice = "粗剪完成：\(doc.clipCount) 个片段，总时长 "
                + "\(Self.fmt(doc.duration))"
                + (placeholders > 0
                   ? "；其中 \(placeholders) 个还没有素材，导出时会跳过"
                   : "")
        }
    }

    // MARK: Tracks

    private var tracksHeight: CGFloat {
        24 + CGFloat(doc.tracks.count) * 46
    }

    private var trackHeaders: some View {
        VStack(spacing: 0) {
            Color.clear.frame(width: 68, height: 24)
            ForEach(doc.tracks) { track in
                trackHeader(track)
            }
        }
        .frame(width: 68)
    }

    private var tracksScroll: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    ruler
                    ForEach(doc.tracks) { track in
                        trackRow(track)
                    }
                }
                // Playhead across ruler + tracks
                Rectangle().fill(Color.red)
                    .frame(width: 2, height: tracksHeight)
                    .offset(x: CGFloat(box.playhead)
                            * CGFloat(pixelsPerSecond))
                    .allowsHitTesting(false)
            }
            .frame(width: contentWidth, alignment: .topLeading)
        }
    }

    private var tracksArea: some View {
        ScrollView(.vertical, showsIndicators: false) {
            HStack(alignment: .top, spacing: 0) {
                trackHeaders
                tracksScroll
            }
        }
        .frame(minHeight: tracksHeight)
        .background(Color.black.opacity(0.35))
    }

    private var ruler: some View {
        let step: Double = pixelsPerSecond >= 40 ? 1
            : (pixelsPerSecond >= 18 ? 5 : 10)
        let marks = Array(stride(from: 0.0,
                                 through: max(doc.duration, 12), by: step))
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(Theme.card)
            ForEach(marks, id: \.self) { t in
                VStack(alignment: .leading, spacing: 0) {
                    Text(Self.fmt(t)).font(.system(size: 9))
                        .foregroundColor(Theme.muted)
                    Rectangle().fill(Theme.muted.opacity(0.6))
                        .frame(width: 1, height: 6)
                }
                .offset(x: CGFloat(t) * CGFloat(pixelsPerSecond))
            }
        }
        .frame(width: contentWidth, height: 24, alignment: .topLeading)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                box.seek(to: min(max(doc.duration, 0),
                                 max(0, Double(value.location.x)
                                     / pixelsPerSecond)))
            })
    }

    private func trackHeader(_ track: TimelineTrack) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 3) {
                Image(systemName: track.kind.icon)
                    .font(.caption2).foregroundColor(Theme.accent)
                Text(track.name).font(.caption2).fontWeight(.semibold)
                    .foregroundColor(.white).lineLimit(1)
            }
            if track.kind == .audio || track.kind == .video {
                Button {
                    store.mutateTimeline(projectID: projectID) { d in
                        var out = d
                        if let i = out.tracks.firstIndex(
                            where: { $0.id == track.id }) {
                            out.tracks[i].muted.toggle()
                        }
                        return out
                    }
                } label: {
                    Image(systemName: track.muted
                          ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.caption2)
                        .foregroundColor(track.muted ? .red : Theme.muted)
                }
            }
        }
        .frame(width: 68, height: 46)
        .background(Theme.card)
        .overlay(Rectangle().fill(Theme.cardBorder).frame(height: 1),
                 alignment: .bottom)
    }

    private func trackRow(_ track: TimelineTrack) -> some View {
        ZStack(alignment: .leading) {
            Rectangle().fill(track.muted
                             ? Color.white.opacity(0.03)
                             : Color.white.opacity(0.05))
            ForEach(track.clips) { clip in
                clipView(clip, track: track)
                    .offset(x: CGFloat(clip.start)
                            * CGFloat(pixelsPerSecond))
            }
        }
        .frame(width: contentWidth, height: 46, alignment: .leading)
        .overlay(Rectangle().fill(Theme.cardBorder).frame(height: 1),
                 alignment: .bottom)
    }

    private func clipColor(_ track: TimelineTrack) -> Color {
        switch track.kind {
        case .video: return Theme.accent
        case .audio: return Color(red: 0.15, green: 0.55, blue: 0.75)
        case .subtitle: return Color(red: 0.5, green: 0.35, blue: 0.8)
        case .text: return Color(red: 0.85, green: 0.35, blue: 0.55)
        case .image: return Color(red: 0.25, green: 0.65, blue: 0.4)
        }
    }

    private func clipView(_ clip: TimelineClip,
                          track: TimelineTrack) -> some View {
        let width = max(20, CGFloat(clip.duration)
                        * CGFloat(pixelsPerSecond))
        let selected = selectedClipID == clip.id
        return ZStack {
            RoundedRectangle(cornerRadius: 7)
                .fill(clipColor(track).opacity(track.muted ? 0.35 : 0.85))
            VStack(alignment: .leading, spacing: 1) {
                Text(clip.text.isEmpty ? clip.title : clip.text)
                    .font(.caption2).fontWeight(.semibold)
                    .foregroundColor(.white).lineLimit(1)
                Text(String(format: "%.1fs%@", clip.duration,
                            clip.speed != 1
                                ? " · \(String(format: "%g", clip.speed))x" : ""))
                    .font(.system(size: 9)).foregroundColor(.white.opacity(0.8))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            // Trim handles
            HStack {
                trimHandle(clip, edge: .leading)
                Spacer()
                trimHandle(clip, edge: .trailing)
            }
        }
        .frame(width: width, height: 38)
        .overlay(RoundedRectangle(cornerRadius: 7)
            .stroke(selected ? Color.white : Color.black.opacity(0.3),
                    lineWidth: selected ? 2.2 : 1))
        .onTapGesture { selectedClipID = clip.id }
        .contextMenu {
            Button { splitSelected(clip) } label: {
                Label("在播放头分割", systemImage: "scissors")
            }
            if track.kind == .subtitle || track.kind == .text {
                Button { openTextEditor(clipID: clip.id) } label: {
                    Label("编辑文本", systemImage: "pencil")
                }
            }
            Button(role: .destructive) {
                store.mutateTimeline(projectID: projectID) {
                    TimelineOps.removeClip($0, clipID: clip.id)
                }
                if selectedClipID == clip.id { selectedClipID = nil }
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
        // Global coordinates + snapshot captured once: no drift,
        // same pattern as canvas node drag.
        .highPriorityGesture(DragGesture(minimumDistance: 5,
                                         coordinateSpace: .global)
            .onChanged { value in
                if dragSnapshot[clip.id] == nil {
                    dragSnapshot[clip.id] = clip
                    selectedClipID = clip.id
                }
                guard let start = dragSnapshot[clip.id] else { return }
                let target = start.start
                    + Double(value.translation.width) / pixelsPerSecond
                store.mutateTimeline(projectID: projectID) {
                    TimelineOps.moveClip($0, clipID: clip.id,
                                         toStart: target,
                                         playhead: box.playhead)
                }
            }
            .onEnded { _ in dragSnapshot[clip.id] = nil })
    }

    private func trimHandle(_ clip: TimelineClip,
                            edge: TimelineOps.TrimEdge) -> some View {
        Rectangle().fill(Color.white.opacity(0.35))
            .frame(width: 9, height: 38)
            .contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance: 2,
                                             coordinateSpace: .global)
                .onChanged { value in
                    let key = clip.id
                    if dragSnapshot[key] == nil {
                        dragSnapshot[key] = clip
                        selectedClipID = clip.id
                    }
                    guard let start = dragSnapshot[key] else { return }
                    let delta = Double(value.translation.width)
                        / pixelsPerSecond
                    store.mutateTimeline(projectID: projectID) { d in
                        // Rebuild from the snapshot each event so
                        // trim math never accumulates error.
                        var base = d
                        if let ti = base.tracks.firstIndex(
                            where: { $0.id == start.trackID }),
                           let ci = base.tracks[ti].clips.firstIndex(
                            where: { $0.id == start.id }) {
                            base.tracks[ti].clips[ci] = start
                        }
                        return TimelineOps.trimClip(
                            base, clipID: clip.id, edge: edge, delta: delta)
                    }
                }
                .onEnded { _ in dragSnapshot[clip.id] = nil })
    }

    // MARK: Inspector

    private func inspector(_ clip: TimelineClip) -> some View {
        let track = selectedTrack
        return ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(clip.title.isEmpty ? "片段" : clip.title)
                        .font(.subheadline).fontWeight(.semibold)
                        .foregroundColor(.white).lineLimit(1)
                    Text("\(Self.fmt(clip.start)) → \(Self.fmt(clip.end))")
                        .font(.caption).foregroundColor(Theme.muted)
                    Spacer()
                    Button { selectedClipID = nil } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(Theme.muted)
                    }
                }
                HStack(spacing: 14) {
                    Button { splitSelected(clip) } label: {
                        Label("分割", systemImage: "scissors")
                    }
                    .disabled(!(box.playhead > clip.start
                                && box.playhead < clip.end))
                    Button {
                        var newID: UUID? = nil
                        store.mutateTimeline(projectID: projectID) {
                            let r = TimelineOps.duplicateClip($0, clipID: clip.id)
                            newID = r.newID
                            return r.doc
                        }
                        selectedClipID = newID ?? selectedClipID
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                    }
                    Button(role: .destructive) {
                        store.mutateTimeline(projectID: projectID) {
                            TimelineOps.removeClip($0, clipID: clip.id)
                        }
                        selectedClipID = nil
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                    Button(role: .destructive) {
                        store.mutateTimeline(projectID: projectID) {
                            TimelineOps.rippleDelete($0, clipID: clip.id)
                        }
                        selectedClipID = nil
                    } label: {
                        Label("Ripple删", systemImage: "arrow.left.to.line")
                    }
                    if track?.kind == .subtitle || track?.kind == .text {
                        Button { openTextEditor(clipID: clip.id) } label: {
                            Label("编辑文本", systemImage: "pencil")
                        }
                    }
                }
                .font(.subheadline).foregroundColor(Theme.accent)

                HStack(spacing: 16) {
                    if track?.kind == .video || track?.kind == .audio
                        || track?.kind == .image {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("倍速").font(.caption).foregroundColor(Theme.muted)
                        Picker("倍速", selection: Binding(
                            get: { clip.speed },
                            set: { speed in
                                store.mutateTimeline(projectID: projectID) {
                                    TimelineOps.setSpeed($0, clipID: clip.id,
                                                         speed: speed)
                                }
                            })) {
                            ForEach([0.25, 0.5, 1.0, 1.5, 2.0, 3.0, 4.0],
                                    id: \.self) { speed in
                                Text("\(String(format: "%g", speed))x")
                                    .tag(speed)
                            }
                        }
                        .pickerStyle(.menu).tint(Theme.accent)
                    }
                    }
                    if track?.kind == .video || track?.kind == .image {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("入场转场").font(.caption)
                                .foregroundColor(Theme.muted)
                            Picker("转场", selection: Binding(
                                get: { clip.transition },
                                set: { value in
                                    store.mutateTimeline(projectID: projectID) {
                                        TimelineOps.updateClip($0, clipID: clip.id) {
                                            $0.transition = value
                                        }
                                    }
                                })) {
                                ForEach(TimelineClip.transitions, id: \.self) { t in
                                    Text(TimelineClip.transitionLabel(t)).tag(t)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 170)
                        }
                    }
                    Spacer()
                }

                if track?.kind == .video || track?.kind == .audio {
                    HStack(spacing: 10) {
                        Text("音量").font(.caption).foregroundColor(Theme.muted)
                        Slider(value: Binding(
                            get: { clip.volume },
                            set: { value in
                                store.mutateTimeline(projectID: projectID) {
                                    TimelineOps.updateClip($0, clipID: clip.id) {
                                        $0.volume = value
                                    }
                                }
                            }), in: 0...1)
                            .tint(Theme.accent)
                        Text(String(format: "%.0f%%", clip.volume * 100))
                            .font(.caption).monospacedDigit()
                            .foregroundColor(.white).frame(width: 44)
                    }
                    HStack(spacing: 18) {
                        Stepper(value: Binding(
                            get: { clip.fadeIn },
                            set: { value in
                                store.mutateTimeline(projectID: projectID) {
                                    TimelineOps.updateClip($0, clipID: clip.id) {
                                        $0.fadeIn = value
                                    }
                                }
                            }), in: 0...max(0.1, min(2, clip.duration)),
                            step: 0.1) {
                            Text("淡入 \(String(format: "%.1f", clip.fadeIn))s")
                                .font(.caption).foregroundColor(.white)
                        }
                        Stepper(value: Binding(
                            get: { clip.fadeOut },
                            set: { value in
                                store.mutateTimeline(projectID: projectID) {
                                    TimelineOps.updateClip($0, clipID: clip.id) {
                                        $0.fadeOut = value
                                    }
                                }
                            }), in: 0...max(0.1, min(2, clip.duration)),
                            step: 0.1) {
                            Text("淡出 \(String(format: "%.1f", clip.fadeOut))s")
                                .font(.caption).foregroundColor(.white)
                        }
                    }
                }
                if clip.sourceURL == nil && clip.sourceFile == nil
                    && (track?.kind == .video || track?.kind == .audio) {
                    Text("这个片段还没有生成好的素材，导出时会跳过")
                        .font(.caption).foregroundColor(.orange)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .frame(maxHeight: 240)
        .background(Theme.card)
    }

    private func splitSelected(_ clip: TimelineClip) {
        var rightID: UUID? = nil
        store.mutateTimeline(projectID: projectID) {
            let r = TimelineOps.splitClip($0, clipID: clip.id, at: box.playhead)
            rightID = r.rightID
            return r.doc
        }
        if rightID == nil {
            notice = "把播放头移到片段中间再分割"
        } else {
            selectedClipID = rightID
        }
    }

    // MARK: Text editor

    private func openTextEditor(clipID: UUID) {
        textEditClipID = clipID
        textEditValue = doc.clip(id: clipID)?.text ?? ""
        showTextEditor = true
    }

    private var textEditorSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("字幕/文本内容").font(.headline).foregroundColor(.white)
                TextEditor(text: $textEditValue)
                    .frame(minHeight: 120)
                    .padding(8)
                    .background(Theme.card).cornerRadius(12)
                    .scrollContentBackground(.hidden)
                    .foregroundColor(.white)
                PrimaryButton(title: "保存", icon: "checkmark") {
                    if let id = textEditClipID {
                        let value = textEditValue
                        store.mutateTimeline(projectID: projectID) {
                            TimelineOps.updateClip($0, clipID: id) {
                                $0.text = value
                                if $0.title == "字幕" || $0.title == "文本" {
                                    $0.title = String(value.prefix(16))
                                }
                            }
                        }
                    }
                    showTextEditor = false
                }
                Spacer()
            }
            .padding(16)
            .background(Theme.bg)
            .navigationTitle("编辑文本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showTextEditor = false }
                }
            }
            .keyboardDoneToolbar()
        }
        .preferredColorScheme(.dark)
    }

    // MARK: Export sheet

    private var exportSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("导出成片").font(.title3).fontWeight(.bold)
                        .foregroundColor(.white)
                    Text("\(doc.aspectRatio) · \(doc.fps)fps · 总时长 \(Self.fmt(doc.duration)) · \(doc.clipCount) 个片段，字幕烧录进画面")
                        .font(.subheadline).foregroundColor(Theme.muted)
                    if let previewWarning {
                        Text(previewWarning).font(.caption)
                            .foregroundColor(.orange)
                    }

                    if let exportNotice {
                        Text(exportNotice).font(.subheadline)
                            .foregroundColor(.orange)
                    }
                    switch store.exportProjectID == projectID
                        ? store.exportState : .idle {
                    case .idle:
                        PrimaryButton(title: "导出 MP4", icon: "film.stack") {
                            store.exportTimeline(projectID: projectID)
                        }
                        .disabled(doc.clipCount == 0)
                    case .running(let progress):
                        VStack(spacing: 10) {
                            ProgressView(value: progress)
                                .tint(Theme.accent)
                            Text("导出中 \(Int(progress * 100))%")
                                .font(.subheadline).foregroundColor(.white)
                            Button("取消导出", role: .destructive) {
                                store.cancelExport()
                            }
                        }
                    case .done(let url, let warnings):
                        VStack(alignment: .leading, spacing: 10) {
                            Label("导出完成", systemImage: "checkmark.circle.fill")
                                .foregroundColor(.green)
                                .font(.headline)
                            ForEach(warnings, id: \.self) { warning in
                                Text("⚠ \(warning)").font(.caption)
                                    .foregroundColor(.orange)
                            }
                            PrimaryButton(
                                title: savingToPhotos ? "保存中…" : "保存到相册",
                                icon: "photo.badge.arrow.down",
                                busy: savingToPhotos) {
                                saveToPhotos(url: url)
                            }
                            ShareLink(item: url) {
                                Label("分享 MP4", systemImage: "square.and.arrow.up")
                                    .fontWeight(.semibold)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(Theme.card)
                                    .foregroundColor(Theme.accent)
                                    .cornerRadius(14)
                            }
                            Button("重新导出") {
                                store.exportState = .idle
                            }
                            .foregroundColor(Theme.muted)
                        }
                    case .failed(let message):
                        VStack(alignment: .leading, spacing: 10) {
                            Label(message, systemImage: "exclamationmark.triangle")
                                .foregroundColor(.red).font(.subheadline)
                            PrimaryButton(title: "重试导出", icon: "arrow.clockwise") {
                                store.exportState = .idle
                                store.exportTimeline(projectID: projectID)
                            }
                        }
                    }

                    Divider().background(Theme.cardBorder)
                    Text("剪辑工程 / 字幕文件").font(.headline)
                        .foregroundColor(.white)
                    HStack(spacing: 10) {
                        sidecarButton("SRT 字幕", kind: "srt")
                        sidecarButton("VTT 字幕", kind: "vtt")
                        sidecarButton("FCPXML", kind: "fcpxml")
                    }
                    Text("FCPXML 可导入达芬奇 / Final Cut / Premiere 继续精剪（倍速/淡入淡出/转场不进 FCPXML，本地素材按 media/ 相对路径引用）")
                        .font(.caption).foregroundColor(Theme.muted)
                    Spacer()
                }
                .padding(16)
            }
            .background(Theme.bg)
            .navigationTitle("导出")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showExport = false }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func sidecarButton(_ title: String, kind: String) -> some View {
        Button {
            do {
                let url = try store.exportSidecar(
                    projectID: projectID, kind: kind)
                // Two sheets cannot stack: close export first.
                showExport = false
                Task {
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    shareURL = url
                }
            } catch {
                exportNotice = (error as? LocalizedError)?
                    .errorDescription ?? error.localizedDescription
            }
        } label: {
            Text(title).font(.subheadline).fontWeight(.semibold)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Theme.card).foregroundColor(Theme.accent)
                .cornerRadius(11)
                .overlay(RoundedRectangle(cornerRadius: 11)
                    .stroke(Theme.cardBorder, lineWidth: 1))
        }
    }

    private func saveToPhotos(url: URL) {
        savingToPhotos = true
        Task {
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(
                        atFileURL: url)
                }
                exportNotice = "已保存到相册"
            } catch {
                exportNotice = "保存失败：\(error.localizedDescription)"
            }
            savingToPhotos = false
        }
    }

    // MARK: Preview rebuild (debounced)

    private func scheduleRebuild(immediate: Bool = false) {
        rebuildTask?.cancel()
        rebuildGeneration += 1
        let generation = rebuildGeneration
        guard let project, project.timeline.clipCount > 0 else {
            box.player.replaceCurrentItem(with: nil)
            box.isPlaying = false
            previewWarning = nil
            buildingPreview = false
            return
        }
        // Playhead must stay inside the (possibly shrunk) timeline.
        if box.playhead > project.timeline.duration {
            box.seek(to: project.timeline.duration)
        }
        let snapshot = project
        rebuildTask = Task {
            if !immediate {
                try? await Task.sleep(nanoseconds: 800_000_000)
                if Task.isCancelled { return }
            }
            buildingPreview = true
            let exporter = TimelineExporter(refsDir: store.refsDir)
            do {
                let built = try await exporter.build(
                    project: snapshot, doc: snapshot.timeline,
                    burnSubtitles: false)
                // A newer edit superseded this build: never replace
                // the player with a stale composition.
                guard generation == rebuildGeneration,
                      !Task.isCancelled else { return }
                let item = AVPlayerItem(asset: built.composition)
                item.videoComposition = built.videoComposition
                item.audioMix = built.audioMix
                let wasPlaying = box.isPlaying
                box.player.replaceCurrentItem(with: item)
                box.seek(to: min(box.playhead, built.duration))
                if wasPlaying { box.player.play() }
                previewWarning = built.warnings.isEmpty
                    ? nil : built.warnings.joined(separator: "；")
            } catch {
                if generation == rebuildGeneration,
                   !Task.isCancelled {
                    previewWarning = (error as? LocalizedError)?
                        .errorDescription ?? error.localizedDescription
                }
            }
            if generation == rebuildGeneration {
                buildingPreview = false
            }
        }
    }
}

/// AVPlayer wrapper: playhead publishing + transport, kept out of
/// the view struct so the periodic observer has a stable owner.
/// Not actor-isolated: the observer fires on the main queue, and
/// transport calls come from the view (main thread).
final class TimelinePlayerBox: ObservableObject {
    let player = AVPlayer()
    @Published var playhead: Double = 0
    @Published var isPlaying = false
    private var observer: Any?

    init() {
        observer = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
            queue: .main) { [weak self] time in
                guard let self else { return }
                if time.seconds.isFinite { self.playhead = time.seconds }
                self.isPlaying = self.player.rate > 0
            }
    }

    deinit {
        if let observer { player.removeTimeObserver(observer) }
    }

    func seek(to seconds: Double) {
        let target = max(0, seconds)
        playhead = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func toggle(duration: Double) {
        if player.rate > 0 {
            player.pause()
            isPlaying = false
        } else {
            if playhead >= duration - 0.05 { seek(to: 0) }
            player.play()
            isPlaying = true
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    var items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items,
                                 applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController,
                                context: Context) {}
}
