import Foundation

/// Phase 7 backend client + pure sync/MCP logic. Foundation only so
/// CI self-tests compile it (Timeline.swift is in the same list for
/// the segments -> subtitle clips conversion). The server half is
/// server/beeftv_backend.py; AppStore glue (settings persistence,
/// sync orchestration, review/transcribe flows) is BackendRuntime.
///
/// Honest-capability rule: a missing backend capability surfaces as
/// BackendError.capabilityMissing with the server's own explanation,
/// never as a fake success.

struct BackendConfig: Codable, Equatable {
    var baseURL: String = ""
    /// Keychain account holding the token; the token itself never
    /// lands in UserDefaults / project JSON.
    var tokenRef: String = "backend-token"

    var isConfigured: Bool {
        guard let url = URL(string: normalizedBaseURL),
              url.scheme == "http" || url.scheme == "https",
              let host = url.host, !host.isEmpty
        else { return false }
        return true
    }
    var normalizedBaseURL: String {
        var s = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        // Bare host typed by hand ("beeftv.example.cn") means https.
        if !s.isEmpty, !s.contains("://") { s = "https://" + s }
        return s
    }
}

struct BackendCapabilities: Codable, Equatable {
    var ffmpeg: Bool = false
    var ffprobe: Bool = false
    var whisper: Bool = false
    var ytDlp: Bool = false
    var visionReview: Bool = false
    var sync: Bool = false
    var mcp: Bool = false

    enum CodingKeys: String, CodingKey {
        case ffmpeg, ffprobe, whisper, sync, mcp
        case ytDlp = "yt_dlp"
        case visionReview = "vision_review"
    }

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ffmpeg = (try? c.decodeIfPresent(Bool.self, forKey: .ffmpeg))
            ?? nil ?? false
        ffprobe = (try? c.decodeIfPresent(Bool.self, forKey: .ffprobe))
            ?? nil ?? false
        whisper = (try? c.decodeIfPresent(Bool.self, forKey: .whisper))
            ?? nil ?? false
        ytDlp = (try? c.decodeIfPresent(Bool.self, forKey: .ytDlp))
            ?? nil ?? false
        visionReview = (try? c.decodeIfPresent(
            Bool.self, forKey: .visionReview)) ?? nil ?? false
        sync = (try? c.decodeIfPresent(Bool.self, forKey: .sync))
            ?? nil ?? false
        mcp = (try? c.decodeIfPresent(Bool.self, forKey: .mcp))
            ?? nil ?? false
    }

    /// One-line capability summary for settings / disabled reasons.
    var summary: String {
        func mark(_ ok: Bool, _ name: String) -> String {
            (ok ? "✓" : "✗") + name
        }
        return [mark(ffmpeg, "FFmpeg"), mark(ffprobe, "FFprobe"),
                mark(whisper, "Whisper转写"),
                mark(visionReview, "审片"), mark(sync, "云同步"),
                mark(mcp, "MCP"), mark(ytDlp, "yt-dlp")]
            .joined(separator: " · ")
    }

    /// Why a backend media tool is unavailable, or nil when usable.
    func unavailableReason(for tool: String) -> String? {
        switch tool {
        case "erase-subtitle", "upscale", "split-scenes",
             "extract-audio", "merge", "loudness":
            return ffmpeg ? nil
                : "后端没装 FFmpeg（/health 里 ffmpeg=false）"
        case "transcribe":
            return whisper ? nil
                : "后端没装 Whisper，可用本机语音识别兜底"
        case "review":
            return visionReview ? nil
                : "后端没配视觉模型，可直连当前渠道审片"
        case "sync":
            return sync ? nil : "后端没开云同步（/health 里 sync=false）"
        case "mcp":
            return mcp ? nil : "后端没开 MCP（/health 里 mcp=false）"
        case "yt-dlp", "download":
            return ytDlp ? nil : "后端没装 yt-dlp"
        default:
            return nil
        }
    }
}

struct BackendHealth: Codable, Equatable {
    var ok: Bool = false
    var version: String = ""
    var authRequired: Bool = false
    var capabilities: BackendCapabilities = BackendCapabilities()

    enum CodingKeys: String, CodingKey {
        case ok, version, capabilities
        case authRequired = "auth_required"
    }
    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? nil ?? false
        version = (try? c.decodeIfPresent(String.self, forKey: .version))
            ?? nil ?? ""
        authRequired = (try? c.decodeIfPresent(
            Bool.self, forKey: .authRequired)) ?? nil ?? false
        capabilities = (try? c.decodeIfPresent(
            BackendCapabilities.self, forKey: .capabilities))
            ?? nil ?? BackendCapabilities()
    }
}

enum BackendError: LocalizedError, Equatable {
    case notConfigured
    case unauthorized
    case capabilityMissing(capability: String, message: String)
    case revisionConflict(serverRevision: Int, message: String)
    case notFound(message: String)
    case http(status: Int, message: String)
    case badResponse(message: String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "还没配置后端服务，去「我的 → 后端服务」填地址和 Token"
        case .unauthorized:
            return "后端 Token 不对（401），检查「我的 → 后端服务」"
        case .capabilityMissing(_, let message):
            return message
        case .revisionConflict(_, let message):
            return message
        case .notFound(let message):
            return message
        case .http(let status, let message):
            return "后端请求失败（HTTP \(status)）：\(message)"
        case .badResponse(let message):
            return message
        }
    }

    /// Map a server error payload {error, message, capability?,
    /// revision?} + HTTP status onto the typed error. Pure, tested.
    static func from(status: Int, payload: [String: Any]) -> BackendError {
        let code = payload["error"] as? String ?? ""
        let message = payload["message"] as? String
            ?? "后端返回 HTTP \(status)"
        switch code {
        case "unauthorized":
            return .unauthorized
        case "capability_missing":
            return .capabilityMissing(
                capability: payload["capability"] as? String ?? "",
                message: message)
        case "revision_conflict":
            let revision = (payload["revision"] as? NSNumber)?.intValue ?? 0
            return .revisionConflict(serverRevision: revision,
                                     message: message)
        case "not_found":
            return .notFound(message: message)
        default:
            if status == 401 { return .unauthorized }
            return .http(status: status, message: message)
        }
    }
}

// MARK: - Transcription segments -> subtitle clips (pure)

struct TranscriptSegment: Codable, Equatable {
    var start: Double
    var end: Double
    var text: String
}

enum SubtitleFactory {
    /// Segments -> subtitle-track clips. `offset` shifts the whole
    /// transcript (e.g. transcribing one video clip that starts at
    /// 12s on the timeline). Empty/degenerate segments drop out;
    /// overlaps are trimmed so the subtitle track never stacks.
    static func clips(from segments: [TranscriptSegment],
                      trackID: UUID, offset: Double = 0,
                      nodeID: UUID? = nil) -> [TimelineClip] {
        let cleaned = segments
            .map { seg -> TranscriptSegment in
                var s = seg
                s.text = s.text.trimmingCharacters(
                    in: .whitespacesAndNewlines)
                return s
            }
            .filter { !$0.text.isEmpty && $0.end > $0.start
                      && $0.start.isFinite && $0.end.isFinite }
            .sorted { $0.start < $1.start }
        var clips: [TimelineClip] = []
        var lastEnd = 0.0
        let shift = offset.isFinite ? offset : 0
        for seg in cleaned {
            let start = max(seg.start + shift, lastEnd, 0)
            let end = seg.end + shift
            guard end - start >= 0.2 else { continue }
            clips.append(TimelineClip(
                trackID: trackID, nodeID: nodeID,
                title: "字幕", start: start, duration: end - start,
                text: seg.text))
            lastEnd = end
        }
        return clips
    }

    /// Replace the doc's subtitle track with transcript clips
    /// (creating the track when missing).
    static func applying(segments: [TranscriptSegment],
                         to doc: TimelineDoc,
                         offset: Double = 0) -> TimelineDoc {
        var out = doc
        if out.firstTrack(kind: .subtitle) == nil {
            out.tracks.append(TimelineTrack(kind: .subtitle, name: "字幕"))
        }
        guard let index = out.tracks.firstIndex(
            where: { $0.kind == .subtitle }) else { return doc }
        let newClips = clips(
            from: segments, trackID: out.tracks[index].id, offset: offset)
        // Empty transcript must not wipe existing subtitles.
        guard !newClips.isEmpty else { return doc }
        out.tracks[index].clips = newClips
        for ti in out.tracks.indices
        where ti != index && out.tracks[ti].kind == .subtitle {
            out.tracks[ti].clips = []
        }
        return TimelineOps.sanitized(out)
    }
}

// MARK: - Cloud sync revision logic (pure)

/// What to do when comparing the local project against the server.
/// `localRevision` = the server revision this device last synced
/// (0 = never), `localDirty` = edited since then (updatedAt newer
/// than the last sync stamp), `remoteRevision` = server's current
/// (nil = not on the server yet).
enum SyncDecision: Equatable {
    case push            // local is ahead / first upload
    case pull            // server is ahead, local clean
    case upToDate
    case conflict        // both moved: user picks keep-local/remote
}

enum SyncLogic {
    static func decide(localRevision: Int, localDirty: Bool,
                       remoteRevision: Int?) -> SyncDecision {
        guard let remote = remoteRevision else {
            return .push   // first upload (even if "clean")
        }
        if remote == localRevision {
            return localDirty ? .push : .upToDate
        }
        if remote > localRevision {
            return localDirty ? .conflict : .pull
        }
        // Server went backwards (restored backup / other device
        // force-pushed): treat like a conflict when we have edits,
        // otherwise re-push our copy to heal the server.
        return localDirty ? .conflict : .push
    }

    /// Dirty check: edited after the last successful sync. The
    /// stamp is the synced snapshot's updatedAt (BackendRuntime),
    /// and disk iso8601 truncation only moves updatedAt earlier,
    /// so a tiny epsilon is safe — a 1s slack would silently drop
    /// edits made within a second of syncing.
    static func isDirty(updatedAt: Date, lastSyncedAt: Date?) -> Bool {
        guard let lastSyncedAt else { return true }
        return updatedAt.timeIntervalSince(lastSyncedAt) > 0.01
    }
}

struct SyncListItem: Codable, Equatable {
    var projectID: String
    var revision: Int
    var updatedAt: String
    var name: String

    enum CodingKeys: String, CodingKey {
        case revision, name
        case projectID = "project_id"
        case updatedAt = "updated_at"
    }
}

// MARK: - MCP config export + external MCP servers (pure)

enum MCPConfigExport {
    /// Manual MCP config JSON for Claude Code / Codex style clients,
    /// pointing at the backend's /mcp endpoint. The token is embedded
    /// because those clients need it in the header — the UI warns
    /// not to share the exported JSON.
    static func json(baseURL: String, token: String,
                     serverName: String = "beeftv") -> String {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if !base.isEmpty, !base.contains("://") { base = "https://" + base }
        let url = base.isEmpty ? "https://你的后端域名/mcp" : base + "/mcp"
        let object: [String: Any] = [
            "mcpServers": [
                serverName: [
                    "type": "http",
                    "url": url,
                    "headers": ["X-BeefTV-Token": token.isEmpty
                                ? "<填后端 Token>" : token],
                ] as [String: Any],
            ],
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8)
        else { return "{}" }
        return text
    }
}

/// An external MCP server the assistant can call (飞书/Blender/…).
/// Token lives in the Keychain under tokenRef, never in this JSON.
struct MCPServerConfig: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var url: String
    var tokenRef: String = ""
    var enabled: Bool = true

    init(id: UUID = UUID(), name: String, url: String,
         tokenRef: String = "", enabled: Bool = true) {
        self.id = id
        self.name = name
        self.url = url
        self.tokenRef = tokenRef.isEmpty ? "mcp-\(id.uuidString)" : tokenRef
        self.enabled = enabled
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, url, tokenRef, enabled
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil ?? UUID()
        name = (try? c.decodeIfPresent(String.self, forKey: .name))
            ?? nil ?? "MCP"
        url = (try? c.decodeIfPresent(String.self, forKey: .url))
            ?? nil ?? ""
        tokenRef = (try? c.decodeIfPresent(String.self, forKey: .tokenRef))
            ?? nil ?? "mcp-\(id.uuidString)"
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled))
            ?? nil ?? true
    }
}

struct MCPToolInfo: Equatable {
    var name: String
    var description: String
}

/// Minimal MCP-over-HTTP JSON-RPC client (stateless POST, same
/// shape our backend serves). Used for external servers and for
/// testing our own /mcp from settings.
struct MCPClient {
    var url: String
    var token: String = ""

    private func rpc(method: String,
                     params: [String: Any]) async throws -> [String: Any] {
        guard let endpoint = URL(string: url) else {
            throw BackendError.badResponse(message: "MCP 地址不合法：\(url)")
        }
        var request = URLRequest(url: endpoint, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json",
                         forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream",
                         forHTTPHeaderField: "Accept")
        let cleanToken = token.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if !cleanToken.isEmpty {
            request.setValue(cleanToken,
                             forHTTPHeaderField: "X-BeefTV-Token")
            request.setValue("Bearer \(cleanToken)",
                             forHTTPHeaderField: "Authorization")
        }
        let body: [String: Any] = ["jsonrpc": "2.0", "id": 1,
                                   "method": method, "params": params]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(
            for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // Some servers answer with SSE framing; take the last
        // data: line that parses as JSON.
        var object = (try? JSONSerialization.jsonObject(with: data))
            as? [String: Any]
        if object == nil,
           let text = String(data: data, encoding: .utf8) {
            for line in text.split(separator: "\n").reversed()
            where line.hasPrefix("data:") {
                let json = line.dropFirst(5)
                    .trimmingCharacters(in: .whitespaces)
                if let parsed = (try? JSONSerialization.jsonObject(
                    with: Data(json.utf8))) as? [String: Any] {
                    object = parsed
                    break
                }
            }
        }
        guard let object else {
            throw BackendError.badResponse(
                message: "MCP 服务器返回了看不懂的内容（HTTP \(status)）")
        }
        if let error = object["error"] as? [String: Any] {
            throw BackendError.badResponse(
                message: "MCP 错误：\(error["message"] as? String ?? "未知")")
        }
        if status >= 400 {
            throw BackendError.from(status: status, payload: object)
        }
        guard let result = object["result"] as? [String: Any] else {
            throw BackendError.badResponse(
                message: "MCP 服务器没返回 result（HTTP \(status)）")
        }
        return result
    }

    func listTools() async throws -> [MCPToolInfo] {
        _ = try? await rpc(method: "initialize", params: [
            "protocolVersion": "2024-11-05",
            "capabilities": [String: Any](),
            "clientInfo": ["name": "BeefTV", "version": "1.0"],
        ])
        let result = try await rpc(method: "tools/list", params: [:])
        let tools = result["tools"] as? [[String: Any]] ?? []
        return tools.compactMap { tool in
            guard let name = tool["name"] as? String else { return nil }
            return MCPToolInfo(
                name: name,
                description: tool["description"] as? String ?? "")
        }
    }

    /// Returns the tool result as text (content[].text joined).
    func callTool(name: String,
                  arguments: [String: Any]) async throws -> String {
        let result = try await rpc(method: "tools/call", params: [
            "name": name, "arguments": arguments,
        ])
        let content = result["content"] as? [[String: Any]] ?? []
        let text = content.compactMap { $0["text"] as? String }
            .joined(separator: "\n")
        if (result["isError"] as? Bool) == true {
            throw BackendError.badResponse(
                message: text.isEmpty ? "MCP 工具执行失败" : text)
        }
        return text.isEmpty ? "（工具没有返回文本）" : text
    }
}

// MARK: - Backend HTTP client

struct BackendClient {
    var config: BackendConfig
    var token: String

    private func request(_ path: String, method: String = "GET",
                         body: [String: Any]? = nil,
                         timeout: TimeInterval = 120) throws -> URLRequest {
        guard config.isConfigured,
              let url = URL(string: config.normalizedBaseURL + path)
        else { throw BackendError.notConfigured }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        let cleanToken = token.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if !cleanToken.isEmpty {
            request.setValue(cleanToken,
                             forHTTPHeaderField: "X-BeefTV-Token")
        }
        if let body {
            request.setValue("application/json",
                             forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(
                withJSONObject: body)
        }
        return request
    }

    private func send(_ path: String, method: String = "GET",
                      body: [String: Any]? = nil,
                      timeout: TimeInterval = 120)
        async throws -> [String: Any] {
        let req = try request(path, method: method, body: body,
                              timeout: timeout)
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let object = (try? JSONSerialization.jsonObject(with: data))
            as? [String: Any]
        if status >= 400 {
            throw BackendError.from(status: status,
                                    payload: object ?? [:])
        }
        // A 200 with an HTML error page / empty body is not a
        // success — never let callers read defaults as truth.
        guard let object else {
            throw BackendError.badResponse(
                message: "后端返回了看不懂的内容（HTTP \(status)），"
                    + "检查后端地址是不是填错了")
        }
        return object
    }

    func health() async throws -> BackendHealth {
        let object = try await send("/health", timeout: 30)
        let data = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(BackendHealth.self, from: data)
    }

    // -- media -------------------------------------------------------------
    /// Returns (base64 payload, note) for video-producing ops.
    func eraseSubtitle(videoData: Data?, videoURL: String?,
                       mode: String) async throws
        -> (data: Data, note: String) {
        var body: [String: Any] = ["mode": mode]
        if let videoData {
            body["video_base64"] = videoData.base64EncodedString()
        } else if let videoURL {
            body["video_url"] = videoURL
        }
        let object = try await send("/media/erase-subtitle",
                                    method: "POST", body: body,
                                    timeout: 600)
        return (try Self.mediaData(object, key: "video_base64"),
                object["note"] as? String ?? "")
    }

    func upscale(imageData: Data, scale: Double) async throws
        -> (data: Data, note: String) {
        let object = try await send("/media/upscale", method: "POST",
                                    body: ["image_base64":
                                           imageData.base64EncodedString(),
                                           "scale": scale],
                                    timeout: 300)
        return (try Self.mediaData(object, key: "image_base64"),
                object["note"] as? String ?? "")
    }

    func splitScenes(videoData: Data?, videoURL: String?)
        async throws -> (cuts: [Double], duration: Double) {
        var body: [String: Any] = [:]
        if let videoData {
            body["video_base64"] = videoData.base64EncodedString()
        } else if let videoURL {
            body["video_url"] = videoURL
        }
        let object = try await send("/media/split-scenes",
                                    method: "POST", body: body,
                                    timeout: 600)
        let cuts = (object["cuts"] as? [Any] ?? []).compactMap {
            ($0 as? NSNumber)?.doubleValue
        }
        let duration = (object["duration"] as? NSNumber)?.doubleValue ?? 0
        return (cuts, duration)
    }

    func extractAudio(videoData: Data?, videoURL: String?)
        async throws -> Data {
        var body: [String: Any] = [:]
        if let videoData {
            body["video_base64"] = videoData.base64EncodedString()
        } else if let videoURL {
            body["video_url"] = videoURL
        }
        let object = try await send("/media/extract-audio",
                                    method: "POST", body: body,
                                    timeout: 600)
        return try Self.mediaData(object, key: "audio_base64")
    }

    func merge(videoURLs: [String]) async throws -> Data {
        let object = try await send("/media/merge", method: "POST",
                                    body: ["video_urls": videoURLs],
                                    timeout: 900)
        return try Self.mediaData(object, key: "video_base64")
    }

    func loudness(videoURL: String?, videoData: Data?,
                  normalize: Bool) async throws
        -> (summary: String, media: Data?) {
        var body: [String: Any] = ["normalize": normalize]
        if let videoData {
            body["video_base64"] = videoData.base64EncodedString()
        } else if let videoURL {
            body["video_url"] = videoURL
        }
        let object = try await send("/media/loudness", method: "POST",
                                    body: body, timeout: 600)
        let measured = object["loudness"] as? [String: Any] ?? [:]
        func loudValue(_ key: String) -> String {
            if let str = measured[key] as? String { return str }
            if let num = measured[key] as? NSNumber {
                return String(format: "%.1f", num.doubleValue)
            }
            return "?"
        }
        let inputI = loudValue("input_i")
        let inputTP = loudValue("input_tp")
        let summary = "综合响度 \(inputI) LUFS，真峰值 \(inputTP) dBTP"
            + "（目标约 -15 LUFS）"
        var media: Data? = nil
        if let encoded = object["video_base64"] as? String {
            media = Data(base64Encoded: encoded)
        }
        return (summary, media)
    }

    private static func mediaData(_ object: [String: Any],
                                  key: String) throws -> Data {
        guard let encoded = object[key] as? String,
              let data = Data(base64Encoded: encoded), !data.isEmpty
        else {
            throw BackendError.badResponse(
                message: "后端没返回处理结果（\(key) 为空）")
        }
        return data
    }

    // -- transcribe / review -------------------------------------------------
    func transcribe(audioData: Data?, audioURL: String?,
                    videoURL: String?, language: String = "zh")
        async throws -> [TranscriptSegment] {
        var body: [String: Any] = ["language": language]
        if let audioData {
            body["audio_base64"] = audioData.base64EncodedString()
        } else if let audioURL {
            body["audio_url"] = audioURL
        } else if let videoURL {
            body["video_url"] = videoURL
        }
        let object = try await send("/transcribe", method: "POST",
                                    body: body, timeout: 900)
        guard let raw = object["segments"] as? [[String: Any]] else {
            throw BackendError.badResponse(
                message: "后端转写没返回 segments")
        }
        return raw.compactMap { seg in
            guard let start = (seg["start"] as? NSNumber)?.doubleValue,
                  let end = (seg["end"] as? NSNumber)?.doubleValue,
                  let text = seg["text"] as? String
            else { return nil }
            return TranscriptSegment(start: start, end: end, text: text)
        }
    }

    func review(framesJPEG: [Data], prompt: String) async throws -> String {
        let object = try await send("/review", method: "POST", body: [
            "frames_base64": framesJPEG.map { $0.base64EncodedString() },
            "prompt": prompt,
        ], timeout: 300)
        guard let text = object["review"] as? String, !text.isEmpty else {
            throw BackendError.badResponse(message: "后端审片没返回内容")
        }
        return text
    }

    // -- sync ------------------------------------------------------------------
    /// Push project JSON data (the Project object as JSON). Returns
    /// the new server revision. Throws .revisionConflict on CAS miss.
    func syncPush(projectID: UUID, baseRevision: Int,
                  projectJSON: Data) async throws -> Int {
        guard let projectObject = (try? JSONSerialization.jsonObject(
            with: projectJSON)) as? [String: Any] else {
            throw BackendError.badResponse(message: "项目数据序列化失败")
        }
        let object = try await send("/sync/push", method: "POST", body: [
            "project_id": projectID.uuidString,
            "revision": baseRevision,
            "data": projectObject,
        ], timeout: 120)
        guard let revision = (object["revision"] as? NSNumber)?
            .intValue, revision > 0 else {
            throw BackendError.badResponse(
                message: "后端同步没返回新版本号，推送可能没成功")
        }
        return revision
    }

    /// Pull: (revision, project JSON data). Throws .notFound when the
    /// project was never pushed.
    func syncPull(projectID: UUID) async throws -> (Int, Data) {
        let object = try await send(
            "/sync/pull?project_id=\(projectID.uuidString)", timeout: 120)
        let revision = (object["revision"] as? NSNumber)?.intValue ?? 0
        guard let dataObject = object["data"],
              let data = try? JSONSerialization.data(
                  withJSONObject: dataObject) else {
            throw BackendError.badResponse(message: "后端同步数据损坏")
        }
        return (revision, data)
    }

    func syncList() async throws -> [SyncListItem] {
        let object = try await send("/sync/list", timeout: 30)
        guard let raw = object["projects"] as? [[String: Any]] else {
            throw BackendError.badResponse(
                message: "后端同步列表格式不对")
        }
        return raw.compactMap { item in
            guard let id = item["project_id"] as? String else { return nil }
            return SyncListItem(
                projectID: id,
                revision: (item["revision"] as? NSNumber)?.intValue ?? 0,
                updatedAt: item["updated_at"] as? String ?? "",
                name: item["name"] as? String ?? "")
        }
    }
}
