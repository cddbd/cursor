import Foundation
import UIKit
import AVFoundation

/// Phase 7 AppStore glue for the backend service: connection test,
/// cloud sync (push/pull/conflict), auto subtitles (backend whisper
/// -> on-device speech fallback), 审片 (backend vision -> direct
/// channel fallback), backend media ops creating nodes, external
/// MCP calls. Pure decision logic lives in Backend.swift (tested);
/// this file is the impure shell and is not in the CI list.

enum SyncOutcome: Equatable {
    case pushed(revision: Int)
    case pulled(revision: Int)
    case upToDate(revision: Int)
    case conflict(localRevision: Int, remoteRevision: Int)

    var summary: String {
        switch self {
        case .pushed(let r): return "已推送到云端（r\(r)）"
        case .pulled(let r): return "已从云端拉取（r\(r)）"
        case .upToDate(let r): return "已是最新（r\(r)）"
        case .conflict(let local, let remote):
            return "同步冲突：本机基于 r\(local)，云端是 r\(remote)"
        }
    }
}

extension AppStore {
    // MARK: Connection

    /// Test + cache capabilities. Returns a user-facing summary;
    /// throws BackendError with an honest message on failure.
    @discardableResult
    func testBackend() async throws -> String {
        let health = try await backendClient.health()
        guard health.ok else {
            backendCapabilities = nil
            throw BackendError.badResponse(
                message: "后端 /health 返回 ok=false，服务不健康")
        }
        // /health is unauthenticated on our backend, so it cannot
        // prove the token. Verify it against an authed endpoint
        // when the server says auth is required.
        var tokenNote = ""
        if health.authRequired {
            if health.capabilities.sync {
                _ = try await backendClient.syncList()
                tokenNote = "；Token 已验证"
            } else {
                tokenNote = "；Token 未验证（后端没开同步，无法校验）"
            }
        } else {
            tokenNote = "；注意后端没设 Token"
        }
        backendCapabilities = health.capabilities
        let summary = "连接成功（后端 v\(health.version)）："
            + health.capabilities.summary + tokenNote
        backendStatus = summary
        return summary
    }

    /// Refresh capabilities if configured; failures only update the
    /// status line (used when opening backend-dependent UI).
    func refreshBackendCapabilities() async {
        guard backendConfigured else {
            backendCapabilities = nil
            return
        }
        do {
            _ = try await testBackend()
        } catch {
            backendCapabilities = nil
            backendStatus = (error as? LocalizedError)?
                .errorDescription ?? error.localizedDescription
        }
    }

    /// Why a backend tool can't run right now, or nil when it can.
    /// Unknown capabilities (never tested) are treated as "try it":
    /// the server's 501 is the honest answer either way.
    func backendUnavailableReason(for tool: String) -> String? {
        guard backendConfigured else {
            return "还没配置后端服务（「我的 → 后端服务」）"
        }
        return backendCapabilities?.unavailableReason(for: tool)
    }

    // MARK: Cloud sync

    private func projectJSONData(_ project: Project) throws -> Data {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        return try enc.encode(project)
    }

    /// Stamp = the synced snapshot's updatedAt, not wall-clock now:
    /// edits made while the request was in flight have a later
    /// updatedAt and must stay dirty.
    private func markSynced(projectID: UUID, revision: Int,
                            snapshotUpdatedAt: Date) {
        syncRevisions[projectID.uuidString] = revision
        syncStamps[projectID.uuidString] =
            snapshotUpdatedAt.timeIntervalSince1970
    }

    func syncRevision(for projectID: UUID) -> Int {
        syncRevisions[projectID.uuidString] ?? 0
    }

    func syncStatusText(for project: Project) -> String {
        let revision = syncRevision(for: project.id)
        if revision == 0 { return "未同步" }
        let stamp = syncStamps[project.id.uuidString]
            .map { Date(timeIntervalSince1970: $0) }
        return SyncLogic.isDirty(updatedAt: project.updatedAt,
                                 lastSyncedAt: stamp)
            ? "云端 r\(revision) · 本机有新修改"
            : "已同步 r\(revision)"
    }

    /// One sync round for a project. Conflict is returned, not
    /// thrown, so the UI can ask keep-local / keep-remote and then
    /// call resolveSyncConflict.
    func syncProject(id: UUID) async throws -> SyncOutcome {
        guard let project = project(id: id) else {
            throw BackendError.notFound(message: "项目不存在")
        }
        let localRevision = syncRevision(for: id)
        let stamp = syncStamps[id.uuidString]
            .map { Date(timeIntervalSince1970: $0) }
        let dirty = SyncLogic.isDirty(updatedAt: project.updatedAt,
                                      lastSyncedAt: stamp)
        let remote = try await backendClient.syncList()
            .first(where: { $0.projectID == id.uuidString })?.revision
        switch SyncLogic.decide(localRevision: localRevision,
                                localDirty: dirty,
                                remoteRevision: remote) {
        case .upToDate:
            return .upToDate(revision: localRevision)
        case .conflict:
            return .conflict(localRevision: localRevision,
                             remoteRevision: remote ?? 0)
        case .push:
            return try await pushProject(project,
                                         baseRevision: localRevision)
        case .pull:
            return try await pullProject(id: id)
        }
    }

    /// Conflict resolution: keepLocal force-pushes on top of the
    /// server revision; otherwise the server copy replaces local.
    func resolveSyncConflict(id: UUID,
                             keepLocal: Bool) async throws -> SyncOutcome {
        guard let project = project(id: id) else {
            throw BackendError.notFound(message: "项目不存在")
        }
        if keepLocal {
            let remote = try await backendClient.syncList()
                .first(where: { $0.projectID == id.uuidString })?
                .revision ?? 0
            return try await pushProject(project, baseRevision: remote)
        }
        return try await pullProject(id: id)
    }

    private func pushProject(_ project: Project,
                             baseRevision: Int) async throws -> SyncOutcome {
        let revision = try await backendClient.syncPush(
            projectID: project.id, baseRevision: baseRevision,
            projectJSON: try projectJSONData(project))
        markSynced(projectID: project.id, revision: revision,
                   snapshotUpdatedAt: project.updatedAt)
        return .pushed(revision: revision)
    }

    private func pullProject(id: UUID) async throws -> SyncOutcome {
        let localUpdatedAt = project(id: id)?.updatedAt
        let (revision, data) = try await backendClient.syncPull(
            projectID: id)
        // Local edits during the pull must not be overwritten.
        if let localUpdatedAt,
           let nowUpdatedAt = project(id: id)?.updatedAt,
           nowUpdatedAt > localUpdatedAt {
            throw BackendError.badResponse(
                message: "拉取期间本机项目有新修改，已取消覆盖，再同步一次")
        }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        var pulled = try dec.decode(Project.self, from: data)
        pulled.id = id
        pulled = pulled.sanitizedForPersistence()
        pulled.updatedAt = Date()
        for ni in pulled.nodes.indices
        where pulled.nodes[ni].status == .running
            || pulled.nodes[ni].status == .queued {
            pulled.nodes[ni].status = .failed
            pulled.nodes[ni].errorMessage = "同步过来的任务已中断，可重试"
        }
        if let index = projects.firstIndex(where: { $0.id == id }) {
            projects[index] = pulled
        } else {
            projects.insert(pulled, at: 0)
        }
        save()
        markSynced(projectID: id, revision: revision,
                   snapshotUpdatedAt: pulled.updatedAt)
        return .pulled(revision: revision)
    }

    /// Sync every project; conflicts are counted, not resolved.
    func syncAllProjects() async throws -> String {
        var pushed = 0, pulled = 0, current = 0
        var conflicts: [String] = [], failures: [String] = []
        for project in projects {
            do {
                switch try await syncProject(id: project.id) {
                case .pushed: pushed += 1
                case .pulled: pulled += 1
                case .upToDate: current += 1
                case .conflict: conflicts.append(project.name)
                }
            } catch {
                // One bad project must not abort the rest.
                failures.append(
                    "「\(project.name)」"
                    + ((error as? LocalizedError)?.errorDescription
                       ?? error.localizedDescription))
            }
        }
        var parts = ["推送 \(pushed)", "拉取 \(pulled)", "已最新 \(current)"]
        if !conflicts.isEmpty {
            parts.append("冲突待处理：\(conflicts.joined(separator: "、"))"
                         + "（在项目长按菜单里逐个解决）")
        }
        if !failures.isEmpty {
            parts.append("失败：\(failures.joined(separator: "；"))")
        }
        let summary = "同步完成：" + parts.joined(separator: " · ")
        backendStatus = summary
        return summary
    }

    // MARK: Auto subtitles

    /// Transcribe the project's voice (first audio node with a
    /// file, else first video node) and replace the subtitle track.
    /// Backend whisper first when configured; on-device speech
    /// recognition as the honest fallback for local files.
    func autoSubtitles(projectID: UUID) async throws -> String {
        guard let project = project(id: projectID) else {
            throw BackendError.notFound(message: "项目不存在")
        }
        let audioNode = project.nodes.first {
            $0.kind == .audio && $0.audioFile != nil
        }
        let videoNode = project.nodes.first {
            $0.kind == .video && $0.hasResult
        }
        guard audioNode != nil || videoNode != nil else {
            throw BackendError.badResponse(
                message: "还没有可转写的素材：先生成配音或视频节点")
        }
        var segments: [TranscriptSegment]? = nil
        var engine = ""
        var backendFailure: String? = nil

        if backendConfigured {
            do {
                if let audioNode, let file = audioNode.audioFile {
                    let data = try? Data(contentsOf:
                        refsDir.appendingPathComponent(file))
                    segments = try await backendClient.transcribe(
                        audioData: data, audioURL: nil, videoURL: nil)
                } else if let videoNode {
                    let (data, url) = try await nodeVideoSource(videoNode)
                    segments = try await backendClient.transcribe(
                        audioData: data, audioURL: nil, videoURL: url)
                }
                if segments?.isEmpty == true { segments = nil }
                engine = "后端 Whisper"
            } catch {
                // Any backend failure (no whisper, offline, bad
                // token) falls back to on-device recognition when
                // a local file exists; the failure is reported if
                // the fallback cannot run either.
                backendFailure = (error as? LocalizedError)?
                    .errorDescription ?? error.localizedDescription
                segments = nil
            }
        }

        if segments == nil {
            // On-device fallback needs a local file.
            var localFile: URL? = nil
            var tempFile: URL? = nil
            if let audioNode, let file = audioNode.audioFile {
                localFile = refsDir.appendingPathComponent(file)
            } else if let videoNode,
                      let file = videoNode.localResultFile {
                let asset = AVURLAsset(
                    url: refsDir.appendingPathComponent(file))
                tempFile = await AudioExtractor.extractM4A(from: asset)
                localFile = tempFile
            }
            guard let localFile else {
                throw BackendError.badResponse(
                    message: backendFailure
                        ?? "素材在云端且没配置后端转写："
                        + "配置后端 Whisper，或先把视频存到本机节点再试")
            }
            segments = try await SpeechTranscriber.transcribe(
                fileURL: localFile)
            engine = "本机语音识别"
            if let tempFile {
                try? FileManager.default.removeItem(at: tempFile)
            }
        }

        guard let segments, !segments.isEmpty else {
            throw BackendError.badResponse(
                message: "转写没返回字幕段，素材里可能没有人声")
        }
        // Time subtitles where the source clip sits on the timeline,
        // not always at zero.
        let sourceNodeID = audioNode?.id ?? videoNode?.id
        let offset = project.timeline.tracks
            .flatMap { $0.clips }
            .first(where: { $0.nodeID == sourceNodeID })?.start ?? 0
        var created = 0
        mutateProject(id: projectID) { proj in
            proj.timeline = SubtitleFactory.applying(
                segments: segments, to: proj.timeline, offset: offset)
            created = TimelineOps.subtitleClips(proj.timeline).count
        }
        guard created > 0 else {
            throw BackendError.badResponse(
                message: "转写段落都太短或为空，没有生成字幕")
        }
        return "自动字幕完成（\(engine)）：\(created) 条，"
            + "已替换字幕轨，可在时间线里逐条改"
            + (backendFailure.map { "（后端转写失败已兜底：\($0)）" } ?? "")
    }

    // MARK: 审片 review

    /// Extract frames from the project's video nodes and review
    /// them: backend vision when available, else the current
    /// channel's multimodal model directly.
    func reviewProject(projectID: UUID,
                       prompt: String) async throws -> String {
        guard let project = project(id: projectID) else {
            throw BackendError.notFound(message: "项目不存在")
        }
        let videos = project.nodes.filter {
            $0.kind == .video && $0.hasResult
        }
        guard !videos.isEmpty else {
            throw BackendError.badResponse(
                message: "还没有生成好的视频节点，先生成再审片")
        }
        var frames: [Data] = []
        var reviewedVideos = 0
        for node in videos.prefix(3) {
            guard let asset = MediaProcessing.videoAsset(
                node, refsDir: refsDir) else { continue }
            let info = await MediaProcessing.videoInfo(asset)
            let duration = info.duration > 0
                ? info.duration : Double(node.duration)
            var gotFrame = false
            for fraction in [0.25, 0.75] where frames.count < 6 {
                if let image = await MediaProcessing.extractFrame(
                    asset: asset, at: duration * fraction) {
                    let small = MediaProcessing.downscaled(
                        image, maxSide: 768)
                    if let jpeg = small.jpegData(
                        compressionQuality: 0.6) {
                        frames.append(jpeg)
                        gotFrame = true
                    }
                }
            }
            if gotFrame { reviewedVideos += 1 }
        }
        guard !frames.isEmpty else {
            throw BackendError.badResponse(
                message: "抽帧失败：视频可能还没下载完整，稍后再试")
        }
        let instruction = prompt.trimmingCharacters(
            in: .whitespacesAndNewlines).isEmpty
            ? "你是短剧审片员。看这几帧（来自 \(reviewedVideos) 条视频），"
                + "分条指出：构图与站位、人物/服装一致性、字幕遮挡、"
                + "画质与穿帮问题，并给出可直接改提示词的修改建议。"
            : prompt
        if backendConfigured,
           backendCapabilities?.visionReview != false {
            do {
                let text = try await backendClient.review(
                    framesJPEG: frames, prompt: instruction)
                return text + "\n\n（后端视觉模型审片，抽帧 \(frames.count) 张）"
            } catch let error as BackendError {
                if case .capabilityMissing = error {
                    // fall through to direct channel
                } else {
                    throw error
                }
            }
        }
        let text = try await api.describeImages(
            model: textModel, imagesData: frames,
            instruction: instruction)
        return text + "\n\n（当前渠道模型直连审片，抽帧 \(frames.count) 张；"
            + "模型若看不了图，结论不可信）"
    }

    // MARK: Backend media ops -> new nodes

    /// (local data, remote url): local file wins, else hand the
    /// server the URL to fetch.
    func nodeVideoSource(_ node: CanvasNode)
        async throws -> (data: Data?, url: String?) {
        if let file = node.localResultFile {
            let base = (file as NSString).lastPathComponent
            let data = try Data(contentsOf:
                refsDir.appendingPathComponent(base))
            return (data, nil)
        }
        if let url = node.resultURL, !url.isEmpty {
            return (nil, url)
        }
        throw BackendError.badResponse(message: "这个节点还没有视频结果")
    }

    func backendEraseSubtitle(projectID: UUID, nodeID: UUID,
                              mode: String) async throws -> String {
        guard let node = node(projectID: projectID, nodeID: nodeID)
        else { throw BackendError.notFound(message: "节点不存在") }
        let (data, url) = try await nodeVideoSource(node)
        let result = try await backendClient.eraseSubtitle(
            videoData: data, videoURL: url, mode: mode)
        guard let file = MediaProcessing.saveData(
            result.data, refsDir: refsDir, prefix: "nosub", ext: "mp4")
        else {
            throw BackendError.badResponse(message: "保存处理结果失败")
        }
        addMediaNode(projectID: projectID, kind: .video,
                     title: "\(node.title) 去字幕", prompt: node.prompt,
                     file: file, near: node, connectFrom: nodeID)
        return "去字幕完成，已存为新视频节点。\(result.note)"
    }

    func backendUpscale(projectID: UUID, nodeID: UUID,
                        scale: Double) async throws -> String {
        guard let node = node(projectID: projectID, nodeID: nodeID),
              let image = await MediaProcessing.loadNodeImage(
                  node, refsDir: refsDir),
              let png = image.pngData() else {
            throw BackendError.badResponse(
                message: "这个节点还没有图片结果")
        }
        let result = try await backendClient.upscale(
            imageData: png, scale: scale)
        guard let file = MediaProcessing.saveData(
            result.data, refsDir: refsDir, prefix: "upscale", ext: "png")
        else {
            throw BackendError.badResponse(message: "保存处理结果失败")
        }
        addMediaNode(projectID: projectID, kind: .image,
                     title: "\(node.title) 超分\(Int(scale))x",
                     prompt: node.prompt, file: file, near: node,
                     connectFrom: nodeID)
        return "超分完成，已存为新图片节点。\(result.note)"
    }

    /// Split a video node into scene clips: backend detects cuts,
    /// local AVFoundation trims each scene into its own node.
    func backendSplitScenes(projectID: UUID,
                            nodeID: UUID) async throws -> String {
        guard let node = node(projectID: projectID, nodeID: nodeID)
        else { throw BackendError.notFound(message: "节点不存在") }
        let (data, url) = try await nodeVideoSource(node)
        let (cuts, duration) = try await backendClient.splitScenes(
            videoData: data, videoURL: url)
        guard !cuts.isEmpty else {
            return "没检测到切点：这条视频可能是一镜到底，"
                + "或切点太柔和（后端阈值 0.4）"
        }
        guard let asset = MediaProcessing.videoAsset(
            node, refsDir: refsDir) else {
            throw BackendError.badResponse(message: "视频素材不可用")
        }
        let info = await MediaProcessing.videoInfo(asset)
        let total = info.duration > 0 ? info.duration : duration
        let cleanCuts = Array(Set(cuts
            .filter { $0.isFinite && $0 > 0.2 && $0 < total - 0.2 }
            .map { ($0 * 10).rounded() / 10 })).sorted()
        let bounds = [0.0] + cleanCuts + [total]
        var made = 0
        for index in 0..<(bounds.count - 1) where made < 12 {
            let start = bounds[index], end = bounds[index + 1]
            guard end - start >= 0.4 else { continue }
            if let file = await MediaProcessing.trimVideo(
                asset: asset, start: start, end: end, refsDir: refsDir) {
                addMediaNode(
                    projectID: projectID, kind: .video,
                    title: "\(node.title) 镜头\(made + 1)",
                    prompt: node.prompt, file: file, near: node,
                    connectFrom: nodeID, offsetIndex: made)
                made += 1
            }
        }
        return "拆镜完成：检测到 \(cleanCuts.count) 个切点，"
            + "已生成 \(made) 个镜头节点"
            + (bounds.count - 1 > 12 ? "（只取前 12 镜）" : "")
    }

    // MARK: External MCP

    func testMCPServer(_ server: MCPServerConfig)
        async throws -> [MCPToolInfo] {
        try await MCPClient(url: server.url,
                            token: mcpToken(for: server)).listTools()
    }

    /// Assistant mcp_call execution (async half; the workspace only
    /// validates the server exists).
    func callExternalMCP(serverName: String, tool: String,
                         argumentsJSON: String) async throws -> String {
        guard let server = mcpServers.first(where: {
            $0.name == serverName && $0.enabled
        }) else {
            throw BackendError.badResponse(
                message: "MCP 服务器「\(serverName)」不存在或已停用")
        }
        let trimmed = argumentsJSON.trimmingCharacters(
            in: .whitespacesAndNewlines)
        let arguments: [String: Any]
        if trimmed.isEmpty || trimmed == "{}" {
            arguments = [:]
        } else if let parsed = (try? JSONSerialization.jsonObject(
            with: Data(trimmed.utf8))) as? [String: Any] {
            arguments = parsed
        } else {
            throw BackendError.badResponse(
                message: "MCP 工具参数不是合法 JSON 对象")
        }
        return try await MCPClient(
            url: server.url, token: mcpToken(for: server))
            .callTool(name: tool, arguments: arguments)
    }
}
