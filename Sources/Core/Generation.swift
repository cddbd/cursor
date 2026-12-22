import Foundation

extension AppStore {
    /// Fire-and-forget wrapper used by canvas/editor/agent entry points.
    func generate(projectID: UUID, nodeID: UUID) {
        Task { await generateNode(projectID: projectID, nodeID: nodeID) }
    }

    /// Run generation for one image/video/audio node, updating its
    /// status live. Awaitable so the batch queue can bound concurrency.
    /// Image/video prompts get @主体设定 injection + subject reference
    /// image fallback; audio is TTS (remote only if an audio model is
    /// configured, otherwise on-device — see Speech.swift).
    func generateNode(projectID: UUID, nodeID: UUID) async {
        guard !generatingNodeIDs.contains(nodeID),
              let node = node(projectID: projectID, nodeID: nodeID),
              node.kind.isGeneratable else { return }
        let rawPrompt = node.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPrompt.isEmpty else {
            updateNode(projectID: projectID, nodeID: nodeID) {
                $0.status = .failed
                $0.errorMessage = node.kind == .audio
                    ? "台词是空的，先写一句再生成配音"
                    : "提示词是空的，先写一句再生成"
            }
            syncShotStatus(projectID: projectID, nodeID: nodeID, status: "failed")
            return
        }
        generatingNodeIDs.insert(nodeID)
        updateNode(projectID: projectID, nodeID: nodeID) {
            $0.status = .queued; $0.progress = 0; $0.errorMessage = nil
        }
        syncShotStatus(projectID: projectID, nodeID: nodeID, status: "queued")
        defer { generatingNodeIDs.remove(nodeID) }

        let api = self.api
        let kind = node.kind, ratio = node.aspectRatio
        let duration = node.duration, audio = node.generateAudio
        let imageModel = self.imageModel, videoModel = self.videoModel
        let audioModel = self.audioModel
        let voice = node.voice, speed = node.speed, emotion = node.emotion
        // Phase 4 generation parameters (sanitized at decode/edit).
        let imageSize = node.imageSize
        let genCount = ParamCompat.clampCount(node.count)
        let seed = node.seed
        let negativePrompt = node.negativePrompt
        let referenceMode = ParamCompat.sanitizeReferenceMode(node.referenceMode)
        let cameraSuffix = ParamCompat.cameraPromptSuffix(
            move: node.cameraMove, focalLength: node.focalLength)

        // @主体 injection (image/video only; audio台词 stays literal).
        var prompt = rawPrompt
        var subjectRefFiles: [String] = []
        if kind == .image || kind == .video {
            let subjects = project(id: projectID)?.subjects ?? []
            let injected = SubjectRef.inject(prompt: rawPrompt, subjects: subjects)
            prompt = injected.prompt
            subjectRefFiles = injected.refFiles
        }
        var upstream = upstreamImageURL(projectID: projectID, nodeID: nodeID)
        var referenceData: Data? = nil
        if let file = node.referenceFile {
            referenceData = try? Data(contentsOf: refsDir.appendingPathComponent(file))
        }
        // Subject reference images: first fills the primary slot when
        // the node has none; the rest ride along as extra references
        // (全能参考 / multi-reference), capped to keep payloads sane.
        var extraReferenceData: [Data] = []
        if kind == .image || kind == .video {
            for file in subjectRefFiles {
                guard let data = try? Data(
                    contentsOf: refsDir.appendingPathComponent(file))
                else { continue }
                if referenceData == nil {
                    referenceData = data
                } else if extraReferenceData.count < 3 {
                    extraReferenceData.append(data)
                }
            }
        }
        var lastFrameData: Data? = nil
        if let file = node.lastFrameFile {
            lastFrameData = try? Data(
                contentsOf: refsDir.appendingPathComponent(file))
        }
        if referenceMode == "none" {
            // 无参考： ignore upstream/subject/reference images entirely.
            upstream = nil
            referenceData = nil
            extraReferenceData = []
            lastFrameData = nil
        }
        if kind == .image, referenceData == nil,
           !extraReferenceData.isEmpty {
            // JSON image path cannot carry extra reference data;
            // promote the first extra so it is not lost.
            referenceData = extraReferenceData.removeFirst()
        }
        if kind == .image,
           referenceMode == "last_frame" || referenceMode == "first_last",
           let lastFrameData, extraReferenceData.count < 3 {
            // Image nodes have no last-frame slot; pass it as an
            // additional reference so the intent is not lost.
            extraReferenceData.append(lastFrameData)
        }

        let progress: (String, Int) -> Void = { [weak self] status, pct in
            Task { @MainActor in
                self?.updateNode(projectID: projectID, nodeID: nodeID) {
                    $0.status = (status == "queued") ? .queued : .running
                    if pct > 0 { $0.progress = pct }
                }
                self?.syncShotStatus(projectID: projectID, nodeID: nodeID,
                                     status: status == "queued" ? "queued" : "running")
            }
        }

        do {
            switch kind {
            case .image:
                // count > 1: one n=count submit, then sequential
                // top-ups if the channel returns fewer (some ignore n).
                // First result is primary; extras land in resultURLs
                // (canvas count badge / editor gallery / assets).
                var urls: [String] = []
                var attempts = 0
                while urls.count < genCount && attempts < genCount {
                    attempts += 1
                    let batch = try await api.generateImages(
                        model: imageModel, prompt: prompt, aspectRatio: ratio,
                        referenceData: referenceData, referenceURL: upstream,
                        size: imageSize == "2K" ? nil
                            : ParamCompat.sizeString(imageSize: imageSize,
                                                     aspect: ratio),
                        count: genCount - urls.count,
                        seed: seed.map { $0 + urls.count },
                        negativePrompt: negativePrompt,
                        extraReferenceData: extraReferenceData,
                        onProgress: progress)
                    for u in batch where !urls.contains(u) {
                        urls.append(u)
                    }
                    if batch.isEmpty { break }
                }
                guard let first = urls.first else {
                    throw APIError(message: "生图接口没有返回图片地址")
                }
                let extras = Array(urls.dropFirst())
                updateNode(projectID: projectID, nodeID: nodeID) {
                    // Phase 5: previous result goes to 生成历史.
                    if $0.resultURL != first {
                        $0.historyURLs = HistoryLogic.appending(
                            previous: $0.resultURL, to: $0.historyURLs)
                    }
                    $0.status = .done; $0.progress = 100
                    $0.resultURL = first
                    $0.resultURLs = extras
                    $0.localResultFile = nil
                    $0.errorMessage = nil
                }
            case .video:
                let url = try await api.generateVideo(
                    model: videoModel, prompt: prompt + cameraSuffix,
                    seconds: duration, ratio: ratio,
                    generateAudio: audio, referenceURL: upstream,
                    referenceData: referenceData, seed: seed,
                    negativePrompt: negativePrompt,
                    referenceMode: referenceMode,
                    lastFrameData: lastFrameData,
                    extraReferenceData: extraReferenceData,
                    onProgress: progress)
                updateNode(projectID: projectID, nodeID: nodeID) {
                    if $0.resultURL != url {
                        $0.historyURLs = HistoryLogic.appending(
                            previous: $0.resultURL, to: $0.historyURLs)
                    }
                    $0.status = .done; $0.progress = 100
                    $0.resultURL = url
                    $0.localResultFile = nil
                    $0.errorMessage = nil
                }
            case .audio:
                updateNode(projectID: projectID, nodeID: nodeID) {
                    $0.status = .running
                }
                let fileName: String
                if !audioModel.trimmingCharacters(in: .whitespaces).isEmpty {
                    let data = try await api.synthesizeSpeech(
                        model: audioModel, input: rawPrompt,
                        voice: VoicePreset.apiVoice(for: voice), speed: speed)
                    fileName = "audio-\(nodeID.uuidString)-\(Int(Date().timeIntervalSince1970)).mp3"
                    try data.write(to: refsDir.appendingPathComponent(fileName),
                                   options: [.atomic])
                } else {
                    // 本机语音合成：代理没有音频模型，这是默认路径。
                    fileName = "audio-\(nodeID.uuidString)-\(Int(Date().timeIntervalSince1970)).caf"
                    try await SpeechRenderer.render(
                        text: rawPrompt, voice: voice, speed: speed,
                        emotion: emotion,
                        to: refsDir.appendingPathComponent(fileName))
                }
                updateNode(projectID: projectID, nodeID: nodeID) {
                    $0.status = .done; $0.progress = 100
                    $0.audioFile = fileName; $0.errorMessage = nil
                }
            default:
                return
            }
            syncShotStatus(projectID: projectID, nodeID: nodeID, status: "done")
        } catch {
            updateNode(projectID: projectID, nodeID: nodeID) {
                $0.status = .failed
                $0.errorMessage = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
            syncShotStatus(projectID: projectID, nodeID: nodeID, status: "failed")
        }
    }

    /// Mirror a generated node's state onto any storyboard shot linked
    /// to it, so the shot table shows live per-shot status.
    func syncShotStatus(projectID: UUID, nodeID: UUID, status: String) {
        guard let p = project(id: projectID),
              p.nodes.contains(where: { n in
                  n.shots.contains(where: {
                      $0.imageNodeID == nodeID || $0.videoNodeID == nodeID
                  })
              }) else { return }
        mutateProject(id: projectID) { proj in
            for ni in proj.nodes.indices {
                for si in proj.nodes[ni].shots.indices
                where proj.nodes[ni].shots[si].imageNodeID == nodeID
                    || proj.nodes[ni].shots[si].videoNodeID == nodeID {
                    proj.nodes[ni].shots[si].status = status
                }
            }
        }
    }

    // MARK: - Batch generation (concurrency-limited queue)

    /// Queue nodes for generation, at most BatchLogic.defaultLimit (3)
    /// running at once. Appends to a live batch instead of replacing it.
    func batchGenerate(projectID: UUID, nodeIDs: [UUID]) {
        guard let p = project(id: projectID) else { return }
        let wanted = nodeIDs.filter { id in
            guard let n = p.nodes.first(where: { $0.id == id }) else { return false }
            return n.kind.isGeneratable
                && !generatingNodeIDs.contains(id)
                && !batchItems.contains(where: {
                    $0.id == id && ($0.status == "queued" || $0.status == "running")
                })
        }
        guard !wanted.isEmpty else { return }
        if !batchLoopRunning {
            // Fresh batch: keep only this project's failures (for retry
            // bookkeeping), drop stale done/cancelled entries.
            batchItems = batchItems.filter {
                $0.status == "failed" && ($0.projectID ?? batchProjectID) == projectID
            }
        }
        batchProjectID = projectID
        batchCancelled = false
        for id in wanted {
            if let idx = batchItems.firstIndex(where: { $0.id == id }) {
                batchItems[idx].status = "queued"
                batchItems[idx].projectID = projectID
            } else {
                let kind = p.nodes.first(where: { $0.id == id })?.kind.rawValue ?? ""
                batchItems.append(BatchItem(id: id, kind: kind, status: "queued",
                                            projectID: projectID))
            }
            updateNode(projectID: projectID, nodeID: id) {
                $0.status = .queued; $0.progress = 0; $0.errorMessage = nil
            }
        }
        publishBatchSummary()
        startBatchLoop()
    }

    /// Cancel queued batch items; ones already running finish on their
    /// own (remote tasks can't be recalled).
    func cancelBatch() {
        batchCancelled = true
        for item in batchItems where item.status == "queued" {
            if let pid = item.projectID ?? batchProjectID {
                updateNode(projectID: pid, nodeID: item.id) {
                    if $0.status == .queued { $0.status = .idle }
                }
                syncShotStatus(projectID: pid, nodeID: item.id, status: "idle")
            }
        }
        for i in batchItems.indices where batchItems[i].status == "queued" {
            batchItems[i].status = "cancelled"
        }
        publishBatchSummary()
    }

    func retryFailedBatch() {
        let failed = batchItems.filter { $0.status == "failed" }
        guard !failed.isEmpty else { return }
        var byProject: [UUID: [UUID]] = [:]
        for item in failed {
            if let pid = item.projectID ?? batchProjectID {
                byProject[pid, default: []].append(item.id)
            }
        }
        for (pid, ids) in byProject {
            batchGenerate(projectID: pid, nodeIDs: ids)
        }
    }

    private func publishBatchSummary() {
        batchSummary = BatchLogic.summary(projectID: batchProjectID, items: batchItems)
    }

    private func startBatchLoop() {
        guard !batchLoopRunning else { return }
        batchLoopRunning = true
        Task { [weak self] in
            while let self {
                if self.batchCancelled
                    && !self.batchItems.contains(where: { $0.status == "running" }) {
                    break
                }
                let running = self.batchItems.filter { $0.status == "running" }.count
                let next = self.batchCancelled ? [] : BatchLogic.nextRunnable(
                    items: self.batchItems, runningCount: running)
                if next.isEmpty {
                    if running == 0 { break }
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    continue
                }
                for id in next {
                    let pid = self.batchItems.first(where: { $0.id == id })?.projectID
                        ?? self.batchProjectID
                    guard let pid else { continue }
                    if let idx = self.batchItems.firstIndex(where: { $0.id == id }) {
                        self.batchItems[idx].status = "running"
                    }
                    self.publishBatchSummary()
                    Task { [weak self] in
                        await self?.generateNode(projectID: pid, nodeID: id)
                        guard let self else { return }
                        let ok = self.node(projectID: pid, nodeID: id)?.status == .done
                        if let idx = self.batchItems.firstIndex(where: { $0.id == id }) {
                            self.batchItems[idx].status = ok ? "done" : "failed"
                        }
                        self.publishBatchSummary()
                    }
                }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            self?.batchLoopRunning = false
            self?.publishBatchSummary()
        }
    }

    // MARK: - Storyboard node: AI拆镜 + per-shot generation

    /// Ask the text model to split the node's script into shots and
    /// fill the shot table. Throws with a readable message on failure.
    func aiSplitStoryboard(projectID: UUID, nodeID: UUID) async throws {
        guard let node = node(projectID: projectID, nodeID: nodeID),
              node.kind == .storyboard else {
            throw APIError(message: "这不是分镜脚本节点")
        }
        let script = node.scriptText.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = node.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = script.isEmpty ? fallback : script
        guard !source.isEmpty else {
            throw APIError(message: "先导入或粘贴剧本，再 AI 拆镜")
        }
        let system = """
        你是短剧分镜师。把用户给的剧本拆成镜头表，只输出一个 JSON 对象，不要解释、不要代码块标记，格式：
        {"shots":[{"visual":"画面描述","dialogue":"台词，没有就空字符串","image_prompt":"首帧画面描述，含人物、场景、光线、构图；涉及主体时用 @主体名 引用","video_prompt":"镜头运动与动作描述，含声音","duration":6,"subjects":"@主体名"}]}
        duration 是 4-15 的整数秒。忠实于剧本的人物、场景和顺序，台词照抄剧本。所有描述用中文，具体可拍。
        """
        let text = try await api.chatStream(model: textModel, messages: [
            ["role": "system", "content": system],
            ["role": "user", "content": "剧本：\n" + source]
        ]) { _ in }
        guard let shots = StoryboardShotsParser.parse(text), !shots.isEmpty else {
            throw APIError(message: "模型没返回可解析的镜头表 JSON，换个说法再试")
        }
        updateNode(projectID: projectID, nodeID: nodeID) { $0.shots = shots }
    }

    /// Create (or reuse) the image/video node for one shot, positioned
    /// right of the storyboard, connected, prompt copied. Returns the
    /// node id. Does not start generation.
    @discardableResult
    func prepareShotNode(projectID: UUID, storyboardID: UUID,
                         shotID: UUID, kind: NodeKind) -> UUID? {
        guard kind == .image || kind == .video,
              let p = project(id: projectID),
              let sb = p.nodes.first(where: { $0.id == storyboardID }),
              let shotIndex = sb.shots.firstIndex(where: { $0.id == shotID })
        else { return nil }
        let shot = sb.shots[shotIndex]
        var prompt = kind == .image
            ? (shot.imagePrompt.isEmpty ? shot.visual : shot.imagePrompt)
            : (shot.videoPrompt.isEmpty ? shot.visual : shot.videoPrompt)
        if kind == .video, !shot.dialogue.isEmpty {
            prompt += "\n台词：\(shot.dialogue)"
        }
        // Carry @主体 refs into the prompt so injection can find them.
        for name in SubjectRef.names(in: shot.subjectRefs)
        where !SubjectRef.names(in: prompt).contains(name) {
            prompt += " @\(name)"
        }
        let title = "镜头\(shot.no) \(kind == .image ? "首帧" : "视频")"
        let existingID = kind == .image ? shot.imageNodeID : shot.videoNodeID

        var targetID: UUID
        if let existingID,
           p.nodes.contains(where: { $0.id == existingID }) {
            targetID = existingID
            updateNode(projectID: projectID, nodeID: existingID) {
                $0.title = title
                $0.prompt = prompt
                $0.aspectRatio = p.aspectRatio
                if $0.referenceFile == nil {
                    $0.referenceFile = p.subjects
                        .first(where: { $0.name == "参考主体" })?
                        .refFiles.first
                }
                if kind == .video { $0.duration = max(4, min(15, shot.duration)) }
            }
        } else {
            let node = CanvasNode(
                kind: kind, title: title, prompt: prompt,
                x: sb.x + (kind == .image ? 300 : 580),
                y: sb.y + Double(shotIndex) * 300,
                aspectRatio: p.aspectRatio,
                duration: max(4, min(15, shot.duration)),
                referenceFile: p.subjects
                    .first(where: { $0.name == "参考主体" })?
                    .refFiles.first)
            targetID = node.id
            mutateProject(id: projectID) { proj in
                proj.nodes.append(node)
                if !proj.connections.contains(where: {
                    $0.from == storyboardID && $0.to == node.id
                }) {
                    proj.connections.append(Connection(from: storyboardID, to: node.id))
                }
                if kind == .video, let imgID = shot.imageNodeID,
                   proj.nodes.contains(where: { $0.id == imgID }),
                   !proj.connections.contains(where: {
                       $0.from == imgID && $0.to == node.id
                   }) {
                    proj.connections.append(Connection(from: imgID, to: node.id))
                }
            }
        }
        updateNode(projectID: projectID, nodeID: storyboardID) { n in
            guard let si = n.shots.firstIndex(where: { $0.id == shotID }) else { return }
            if kind == .image { n.shots[si].imageNodeID = targetID }
            else { n.shots[si].videoNodeID = targetID }
            n.shots[si].status = "queued"
        }
        return targetID
    }

    /// Generate one shot's first frame / video now.
    func generateShot(projectID: UUID, storyboardID: UUID,
                      shotID: UUID, kind: NodeKind) {
        guard let target = prepareShotNode(
            projectID: projectID, storyboardID: storyboardID,
            shotID: shotID, kind: kind) else { return }
        generate(projectID: projectID, nodeID: target)
    }

    /// Batch-generate every shot's first frames (kind .image) or
    /// videos (kind .video) through the concurrency-limited queue.
    func batchGenerateShots(projectID: UUID, storyboardID: UUID, kind: NodeKind) {
        guard let sb = node(projectID: projectID, nodeID: storyboardID) else { return }
        var ids: [UUID] = []
        for shot in sb.shots {
            if let id = prepareShotNode(projectID: projectID,
                                        storyboardID: storyboardID,
                                        shotID: shot.id, kind: kind) {
                ids.append(id)
            }
        }
        batchGenerate(projectID: projectID, nodeIDs: ids)
    }

    struct StoryboardResult {
        var sceneCount: Int
        var projectID: UUID
        var title: String
    }

    /// Convert a user-confirmed plan into a storyboard project. Only called
    /// after the user taps 确认方案 (or the explicit direct-generate path).
    func buildStoryboard(plan: String, conversation: [String],
                         styles: [String], ratio: String? = nil,
                         referenceFiles: [String] = [])
        async throws -> StoryboardResult {
        let idea = AssistantFlow.conversionPrompt(
            plan: plan, conversation: conversation, styles: styles,
            ratio: ratio, attachmentCount: referenceFiles.count)
        return try await buildStoryboard(
            idea: idea, ratio: ratio ?? composerAspect,
            referenceFiles: referenceFiles)
    }

    /// Ask the text model for a structured storyboard, create a NEW project
    /// for it (never dump into the sample/current project), build nodes there.
    func buildStoryboard(idea: String, ratio: String = "9:16",
                         referenceFiles: [String] = [])
        async throws -> StoryboardResult {
        let ratio = ParamCompat.sanitizeAspect(ratio)
        let text = try await api.chatStream(model: textModel, messages: [
            ["role": "system", "content": AssistantFlow.storyboardSystemPrompt],
            ["role": "user", "content": idea]
        ]) { _ in }
        guard let parsed = StoryboardParser.parse(text) else {
            throw APIError(message: "模型没返回可解析的分镜 JSON，换个说法再试")
        }
        var title = parsed.title
        if title.isEmpty { title = "未命名短剧" }
        let positions = CanvasMath.storyboardPositions(sceneCount: parsed.scenes.count)
        var newNodes: [CanvasNode] = []
        var newConns: [Connection] = []
        var prevVideo: CanvasNode? = nil
        for (i, scene) in parsed.scenes.enumerated() {
            let img = CanvasNode(kind: .image, title: "\(scene.title) 首帧",
                prompt: scene.imagePrompt,
                x: Double(positions[i].image.x), y: Double(positions[i].image.y),
                aspectRatio: ratio, referenceFile: referenceFiles.first)
            let vid = CanvasNode(kind: .video, title: "\(scene.title) 视频",
                prompt: scene.videoPrompt,
                x: Double(positions[i].video.x), y: Double(positions[i].video.y),
                aspectRatio: ratio,
                duration: scene.duration,
                referenceFile: referenceFiles.first)
            newNodes.append(img); newNodes.append(vid)
            newConns.append(Connection(from: img.id, to: vid.id))
            if let prev = prevVideo { newConns.append(Connection(from: prev.id, to: img.id)) }
            prevVideo = vid
        }
        var timeline = TimelineDoc.default
        timeline.aspectRatio = ratio
        let project = Project(name: title, nodes: newNodes,
                              connections: newConns, timeline: timeline,
                              aspectRatio: ratio)
        projects.insert(project, at: 0)
        if !referenceFiles.isEmpty {
            applyComposerContext(projectID: project.id, ratio: ratio,
                                 referenceFiles: referenceFiles)
        }
        currentProjectID = project.id
        save()
        // 打开画布时镜头直接对准这批新节点
        requestCanvasFocus(ids: newNodes.map { $0.id })
        return StoryboardResult(sceneCount: parsed.scenes.count, projectID: project.id, title: title)
    }
}
