import Foundation

struct APIError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// Client for the user's muse proxy (OpenAI-compatible surface, shapes verified
/// against muse2api app.py):
///  - GET  /models                       -> {data:[{id}]}
///  - POST /chat/completions             -> choices[0].message.content / SSE delta.content
///  - POST /images/generations {async}   -> 202 {id,status} then GET /images/tasks/{id}
///  - POST /images/edits (multipart)     -> same task shape when async=true
///  - POST /videos {seconds,ratio,generate_audio,media} -> {id,status}
///    GET  /videos/{id}                  -> {status,progress,url,video_url,data:[{url}]}
struct APIClient {
    var baseURL: String
    var apiKey: String

    private var root: String {
        var s = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    private func request(_ path: String, method: String = "GET",
                         json: [String: Any]? = nil, timeout: TimeInterval = 60) throws -> URLRequest {
        guard let url = URL(string: root + path) else {
            throw APIError(message: "Base URL 不合法：\(baseURL)")
        }
        if apiKey.trimmingCharacters(in: .whitespaces).isEmpty {
            throw APIError(message: "还没填 API Key，去「我的」里填一次")
        }
        var r = URLRequest(url: url, timeoutInterval: timeout)
        r.httpMethod = method
        r.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        if let json {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        return r
    }

    private func parse(_ data: Data, _ resp: URLResponse) throws -> [String: Any] {
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if code >= 400 {
            var msg = "请求失败（HTTP \(code)）"
            if let err = obj["error"] as? [String: Any], let m = err["message"] as? String { msg = m }
            else if let d = obj["detail"] as? String { msg = d }
            else if let m = obj["message"] as? String { msg = m }
            if code == 401 { msg = "API Key 无效或缺失（401）" }
            throw APIError(message: msg)
        }
        return obj
    }

    func models() async throws -> [String] {
        let (data, resp) = try await URLSession.shared.data(for: request("/models", timeout: 30))
        let obj = try parse(data, resp)
        let list = obj["data"] as? [[String: Any]] ?? []
        return list.compactMap { $0["id"] as? String }
    }

    // MARK: Chat (streaming SSE, falls back to plain JSON shape)
    func chatStream(model: String, messages: [[String: String]],
                    onDelta: @escaping (String) -> Void) async throws -> String {
        let req = try request("/chat/completions", method: "POST", json: [
            "model": model, "messages": messages, "stream": true
        ], timeout: 300)
        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code >= 400 {
            var body = ""
            for try await line in bytes.lines { body += line }
            let obj = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
            let msg = ((obj?["error"] as? [String: Any])?["message"] as? String)
                ?? "请求失败（HTTP \(code)）"
            throw APIError(message: code == 401 ? "API Key 无效或缺失（401）" : msg)
        }
        var full = ""
        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any]
            else { continue }
            if let err = obj["error"] as? [String: Any], let m = err["message"] as? String {
                throw APIError(message: m)
            }
            let choices = obj["choices"] as? [[String: Any]] ?? []
            if let delta = choices.first?["delta"] as? [String: Any],
               let piece = delta["content"] as? String, !piece.isEmpty {
                full += piece; onDelta(piece)
            } else if let msg = choices.first?["message"] as? [String: Any],
                      let content = msg["content"] as? String, !content.isEmpty {
                full += content; onDelta(content)
            }
        }
        if full.isEmpty { throw APIError(message: "模型没有返回内容，稍后再试") }
        return full
    }

    // MARK: Chat with tools (non-streaming; proven against the muse
    // proxy 2026-12-22: finish_reason=tool_calls + standard tool_calls,
    // role=tool results flattened server-side for the next round)
    func chatWithTools(model: String, messages: [[String: Any]],
                       tools: [[String: Any]]) async throws -> AgentResponse {
        let req = try request("/chat/completions", method: "POST", json: [
            "model": model, "messages": messages, "tools": tools,
            "stream": false
        ], timeout: 300)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let obj = try parse(data, resp)
        let response = AgentTools.parseChatResponse(obj)
        if response.text.isEmpty && response.toolCalls.isEmpty {
            throw APIError(message: "模型没有返回内容，稍后再试")
        }
        return response
    }

    /// Non-streaming chat, returns assistant text. Used where a single
    /// JSON answer is wanted without delta handling.
    func chatJSON(model: String, messages: [[String: String]]) async throws -> String {
        let req = try request("/chat/completions", method: "POST", json: [
            "model": model, "messages": messages, "stream": false
        ], timeout: 300)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let obj = try parse(data, resp)
        let choices = obj["choices"] as? [[String: Any]] ?? []
        let message = choices.first?["message"] as? [String: Any] ?? [:]
        if let content = message["content"] as? String, !content.isEmpty {
            return content
        }
        throw APIError(message: "模型没有返回内容，稍后再试")
    }

    /// Remote TTS: POST /audio/speech -> audio bytes (mp3).
    /// Only used when the user configured an audio model in Settings;
    /// the default muse proxy has no audio model (checked 2026-12-22),
    /// so audio nodes normally synthesize on-device (Speech.swift).
    func synthesizeSpeech(model: String, input: String, voice: String,
                          speed: Double) async throws -> Data {
        let req = try request("/audio/speech", method: "POST", json: [
            "model": model, "input": input, "voice": voice,
            "speed": max(0.25, min(4.0, speed)),
            "response_format": "mp3",
        ], timeout: 180)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code >= 400 {
            _ = try parse(data, resp)   // throws with server message
            throw APIError(message: "配音接口请求失败（HTTP \(code)）")
        }
        guard !data.isEmpty else {
            throw APIError(message: "配音接口没有返回音频")
        }
        return data
    }

    // MARK: Image generation (async task + poll)
    func generateImage(model: String, prompt: String, aspectRatio: String,
                       referenceData: Data?, referenceURL: String?,
                       onProgress: @escaping (String, Int) -> Void) async throws -> String {
        let taskID: String
        if let referenceData {
            taskID = try await submitImageEdit(model: model, prompt: prompt,
                                               aspectRatio: aspectRatio, imageData: referenceData)
        } else {
            var body: [String: Any] = ["model": model, "prompt": prompt,
                                       "aspect_ratio": aspectRatio, "async": true]
            if let referenceURL { body["images"] = [referenceURL] }
            let (data, resp) = try await URLSession.shared.data(
                for: request("/images/generations", method: "POST", json: body, timeout: 120))
            let obj = try parse(data, resp)
            if let url = Self.imageURL(from: obj) { return url }
            guard let id = (obj["id"] as? String) ?? (obj["task_id"] as? String) else {
                throw APIError(message: "生图接口没有返回任务 ID")
            }
            taskID = id
        }
        return try await poll(path: "/images/tasks/\(taskID)", onProgress: onProgress) { obj in
            Self.imageURL(from: obj)
        }
    }

    private func submitImageEdit(model: String, prompt: String, aspectRatio: String,
                                 imageData: Data) async throws -> String {
        var req = try request("/images/edits", method: "POST", timeout: 120)
        let boundary = "beeftv-\(UUID().uuidString)"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        field("model", model); field("prompt", prompt)
        field("aspect_ratio", aspectRatio); field("async", "true")
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"ref.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(imageData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        req.httpBody = body
        let (data, resp) = try await URLSession.shared.data(for: req)
        let obj = try parse(data, resp)
        guard let id = (obj["id"] as? String) ?? (obj["task_id"] as? String) else {
            if let url = Self.imageURL(from: obj) { return url }
            throw APIError(message: "图生图接口没有返回任务 ID")
        }
        return id
    }

    static func imageURL(from obj: [String: Any]) -> String? {
        if let data = obj["data"] as? [[String: Any]],
           let url = data.first?["url"] as? String, !url.isEmpty { return url }
        if let url = obj["url"] as? String, !url.isEmpty { return url }
        if let result = obj["result"] as? [String: Any],
           let url = result["url"] as? String, !url.isEmpty { return url }
        return nil
    }

    // MARK: Video generation (submit + poll)
    func generateVideo(model: String, prompt: String, seconds: Int, ratio: String,
                       generateAudio: Bool, referenceURL: String?, referenceData: Data?,
                       onProgress: @escaping (String, Int) -> Void) async throws -> String {
        var body: [String: Any] = ["model": model, "prompt": prompt,
                                   "seconds": max(4, min(30, seconds)), "ratio": ratio,
                                   "generate_audio": generateAudio]
        var media: [[String: Any]] = []
        if let referenceData {
            let b64 = referenceData.base64EncodedString()
            media.append(["type": "reference_image", "url": "data:image/jpeg;base64,\(b64)"])
        } else if let referenceURL {
            media.append(["type": "reference_image", "url": referenceURL])
        }
        if !media.isEmpty { body["media"] = media }
        let (data, resp) = try await URLSession.shared.data(
            for: request("/videos", method: "POST", json: body, timeout: 120))
        let obj = try parse(data, resp)
        guard let id = (obj["id"] as? String) ?? (obj["task_id"] as? String) else {
            throw APIError(message: "生视频接口没有返回任务 ID")
        }
        return try await poll(path: "/videos/\(id)", onProgress: onProgress) { obj in
            if let u = obj["url"] as? String, !u.isEmpty { return u }
            if let u = obj["video_url"] as? String, !u.isEmpty { return u }
            if let d = obj["data"] as? [[String: Any]], let u = d.first?["url"] as? String { return u }
            if let v = obj["video"] as? [String: Any], let u = v["url"] as? String { return u }
            if let r = obj["result"] as? [String: Any], let u = r["url"] as? String { return u }
            return nil
        }
    }

    /// Poll a generation task until completed/failed. ~15 min ceiling.
    private func poll(path: String, onProgress: @escaping (String, Int) -> Void,
                      extract: ([String: Any]) -> String?) async throws -> String {
        for _ in 0..<180 {
            let (data, resp) = try await URLSession.shared.data(for: request(path, timeout: 30))
            let obj = try parse(data, resp)
            let status = (obj["status"] as? String) ?? ""
            let progress = (obj["progress"] as? NSNumber)?.intValue ?? 0
            onProgress(status, progress)
            switch status {
            case "completed", "succeeded", "success", "done":
                if let url = extract(obj) { return url }
                throw APIError(message: "任务完成但没有返回结果地址")
            case "failed", "error", "cancelled":
                throw APIError(message: (obj["error"] as? String) ?? "生成失败，稍后重试")
            default:
                break
            }
            try await Task.sleep(nanoseconds: 5_000_000_000)
        }
        throw APIError(message: "生成超时（15 分钟），任务可能还在服务端跑，稍后重试")
    }
}
