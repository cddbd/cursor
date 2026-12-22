import Foundation

extension AppStore {
    /// Run image/video generation for a node, updating its status live.
    func generate(projectID: UUID, nodeID: UUID) {
        guard !generatingNodeIDs.contains(nodeID),
              let node = node(projectID: projectID, nodeID: nodeID),
              node.kind != .text else { return }
        let prompt = node.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else {
            updateNode(projectID: projectID, nodeID: nodeID) {
                $0.status = .failed; $0.errorMessage = "提示词是空的，先写一句再生成"
            }
            return
        }
        generatingNodeIDs.insert(nodeID)
        updateNode(projectID: projectID, nodeID: nodeID) {
            $0.status = .queued; $0.progress = 0; $0.errorMessage = nil
        }
        let api = self.api
        let upstream = upstreamImageURL(projectID: projectID, nodeID: nodeID)
        var referenceData: Data? = nil
        if let file = node.referenceFile {
            referenceData = try? Data(contentsOf: refsDir.appendingPathComponent(file))
        }
        let kind = node.kind, ratio = node.aspectRatio
        let duration = node.duration, audio = node.generateAudio
        let imageModel = self.imageModel, videoModel = self.videoModel
        Task { [weak self] in
            do {
                let url: String
                let progress: (String, Int) -> Void = { [weak self] status, pct in
                    Task { @MainActor in
                        self?.updateNode(projectID: projectID, nodeID: nodeID) {
                            $0.status = (status == "queued") ? .queued : .running
                            if pct > 0 { $0.progress = pct }
                        }
                    }
                }
                if kind == .image {
                    url = try await api.generateImage(
                        model: imageModel, prompt: prompt, aspectRatio: ratio,
                        referenceData: referenceData, referenceURL: upstream,
                        onProgress: progress)
                } else {
                    url = try await api.generateVideo(
                        model: videoModel, prompt: prompt, seconds: duration, ratio: ratio,
                        generateAudio: audio, referenceURL: upstream,
                        referenceData: referenceData, onProgress: progress)
                }
                self?.updateNode(projectID: projectID, nodeID: nodeID) {
                    $0.status = .done; $0.progress = 100
                    $0.resultURL = url; $0.errorMessage = nil
                }
            } catch {
                self?.updateNode(projectID: projectID, nodeID: nodeID) {
                    $0.status = .failed
                    $0.errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
            }
            self?.generatingNodeIDs.remove(nodeID)
        }
    }

    struct StoryboardResult {
        var sceneCount: Int
        var projectID: UUID
        var title: String
    }

    /// Convert a user-confirmed plan into a storyboard project. Only called
    /// after the user taps 确认方案 (or the explicit direct-generate path).
    func buildStoryboard(plan: String, conversation: [String],
                         styles: [String]) async throws -> StoryboardResult {
        let idea = AssistantFlow.conversionPrompt(plan: plan,
                                                  conversation: conversation,
                                                  styles: styles)
        return try await buildStoryboard(idea: idea)
    }

    /// Ask the text model for a structured storyboard, create a NEW project
    /// for it (never dump into the sample/current project), build nodes there.
    func buildStoryboard(idea: String) async throws -> StoryboardResult {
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
                x: Double(positions[i].image.x), y: Double(positions[i].image.y))
            let vid = CanvasNode(kind: .video, title: "\(scene.title) 视频",
                prompt: scene.videoPrompt,
                x: Double(positions[i].video.x), y: Double(positions[i].video.y),
                duration: scene.duration)
            newNodes.append(img); newNodes.append(vid)
            newConns.append(Connection(from: img.id, to: vid.id))
            if let prev = prevVideo { newConns.append(Connection(from: prev.id, to: img.id)) }
            prevVideo = vid
        }
        let project = Project(name: title, nodes: newNodes, connections: newConns)
        projects.insert(project, at: 0)
        currentProjectID = project.id
        save()
        // 打开画布时镜头直接对准这批新节点
        requestCanvasFocus(ids: newNodes.map { $0.id })
        return StoryboardResult(sceneCount: parsed.scenes.count, projectID: project.id, title: title)
    }
}
