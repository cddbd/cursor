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

    /// Ask the text model for a structured storyboard, create a NEW project
    /// for it (never dump into the sample/current project), build nodes there.
    func buildStoryboard(idea: String) async throws -> StoryboardResult {
        let system = """
        你是短剧分镜师。把用户的创意拆成 4-8 个镜头，只输出一个 JSON 对象，不要解释、不要代码块标记，格式：
        {"title":"片名","scenes":[{"title":"镜头1","image_prompt":"首帧画面描述，含人物、场景、光线、构图","video_prompt":"镜头运动与动作描述，含声音","duration":6}]}
        duration 是 4-15 的整数秒。所有描述用中文，具体可拍。
        """
        let text = try await api.chatStream(model: textModel, messages: [
            ["role": "system", "content": system],
            ["role": "user", "content": idea]
        ]) { _ in }
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"),
              let data = String(text[start...end]).data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let scenes = obj["scenes"] as? [[String: Any]], !scenes.isEmpty else {
            throw APIError(message: "模型没返回可解析的分镜 JSON，换个说法再试")
        }
        var title = ((obj["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty {
            title = String(idea.prefix(14))
        }
        // 每镜头一行（首帧左、视频右），从画布左上起排，手机宽度内可读
        var newNodes: [CanvasNode] = []
        var newConns: [Connection] = []
        var prevVideo: CanvasNode? = nil
        for (i, scene) in scenes.enumerated() {
            let name = (scene["title"] as? String) ?? "镜头\(i + 1)"
            let rowY = 60 + Double(i) * 300
            let img = CanvasNode(kind: .image, title: "\(name) 首帧",
                prompt: (scene["image_prompt"] as? String) ?? "",
                x: 40, y: rowY)
            let dur = (scene["duration"] as? NSNumber)?.intValue ?? 6
            let vid = CanvasNode(kind: .video, title: "\(name) 视频",
                prompt: (scene["video_prompt"] as? String) ?? "",
                x: 300, y: rowY,
                duration: max(4, min(15, dur)))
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
        return StoryboardResult(sceneCount: scenes.count, projectID: project.id, title: title)
    }
}
