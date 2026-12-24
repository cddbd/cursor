import Foundation

struct APIError: LocalizedError {
    var message: String
    /// True when the submit may have reached the channel and could
    /// already be charged (transport drop / poll ceiling). Callers
    /// must warn before any resubmit; batch retry skips these.
    var uncertain: Bool = false
    /// Terminal task failure: polling must stop, not retry.
    var terminal: Bool = false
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
    /// openai = full surface (chat/tools/image/video/audio).
    /// gemini / anthropic = chat request shaping only (Phase 4);
    /// generation endpoints stay OpenAI-shaped.
    var protocolKind: String = "openai"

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
            if let err = obj["error"] as? [String: Any],
               let m = err["message"] as? String, !m.isEmpty {
                msg = "\(m)（HTTP \(code)）"
            } else if let err = obj["error"] as? String, !err.isEmpty {
                msg = "\(err)（HTTP \(code)）"
            } else if let d = obj["detail"] as? String, !d.isEmpty {
                msg = "\(d)（HTTP \(code)）"
            } else if let d = obj["detail"] as? [String: Any],
                      let m = d["message"] as? String, !m.isEmpty {
                msg = "\(m)（HTTP \(code)）"
            } else if let m = obj["message"] as? String, !m.isEmpty {
                msg = "\(m)（HTTP \(code)）"
            }
            if code == 401 { msg = "API Key 无效或缺失（401）" }
            if code == 429 { msg += "，请求太频繁，稍等再试" }
            throw APIError(message: msg)
        }
        return obj
    }

    /// Image/video/audio generation endpoints are OpenAI-shaped.
    /// Sending them to a native Anthropic/Gemini base only yields a
    /// confusing 404, so fail before any submit with the real reason.
    private func requireOpenAIForGeneration(_ what: String) throws {
        guard protocolKind == "openai" else {
            throw APIError(message: "\(what)需要 OpenAI 兼容渠道，当前渠道协议是 "
                + "\(ModelChannel.protocolLabel(protocolKind))"
                + "（只能文本对话）。去「我的 → 渠道」切换或新建 OpenAI 兼容渠道")
        }
    }

    /// A transport failure on a generation submit is uncertain:
    /// the request may have reached the channel and been charged.
    private func submitData(_ req: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await URLSession.shared.data(for: req)
        } catch let error as URLError {
            throw APIError(
                message: "提交时网络中断（\(error.localizedDescription)），"
                    + PollLogic.uncertainMarker
                    + "到渠道并可能已计费，先别立即重试，去渠道后台核对后再决定",
                uncertain: true)
        }
    }

    func models() async throws -> [String] {
        switch protocolKind {
        case "anthropic":
            let req = try rawRequest(
                urlString: anthropicBase + "/models", method: "GET",
                headers: anthropicHeaders, json: nil, timeout: 30)
            let (data, resp) = try await URLSession.shared.data(for: req)
            let obj = try parse(data, resp)
            let list = obj["data"] as? [[String: Any]] ?? []
            return ChannelLogic.dedupeModels(
                list.compactMap { $0["id"] as? String })
        case "gemini":
            let req = try rawRequest(
                urlString: geminiBase + "/models?key=" + encodedKey,
                method: "GET", headers: [:], json: nil, timeout: 30)
            let (data, resp) = try await URLSession.shared.data(for: req)
            let obj = try parse(data, resp)
            let list = obj["models"] as? [[String: Any]] ?? []
            return ChannelLogic.dedupeModels(list.compactMap { item -> String? in
                guard let name = item["name"] as? String else { return nil }
                return name.hasPrefix("models/")
                    ? String(name.dropFirst("models/".count)) : name
            })
        default:
            let (data, resp) = try await URLSession.shared.data(for: request("/models", timeout: 30))
            let obj = try parse(data, resp)
            if let list = obj["data"] as? [[String: Any]] {
                return ChannelLogic.dedupeModels(
                    list.compactMap { $0["id"] as? String })
            }
            // Some compatible channels return bare id strings.
            return ChannelLogic.dedupeModels(
                obj["data"] as? [String] ?? [])
        }
    }

    // MARK: Non-OpenAI chat shaping (anthropic / gemini)

    private var anthropicBase: String {
        root.hasSuffix("/v1") ? root : root + "/v1"
    }
    private var anthropicHeaders: [String: String] {
        ["x-api-key": apiKey, "anthropic-version": "2023-06-01"]
    }
    private var geminiBase: String {
        if root.contains("/v1beta") || root.hasSuffix("/v1") { return root }
        return root + "/v1beta"
    }
    private var encodedKey: String {
        apiKey.addingPercentEncoding(
            withAllowedCharacters: CharacterSet.alphanumerics
                .union(CharacterSet(charactersIn: "-._~"))) ?? apiKey
    }

    private func rawRequest(urlString: String, method: String,
                            headers: [String: String],
                            json: [String: Any]?,
                            timeout: TimeInterval) throws -> URLRequest {
        guard let url = URL(string: urlString) else {
            throw APIError(message: "Base URL 不合法：\(baseURL)")
        }
        if apiKey.trimmingCharacters(in: .whitespaces).isEmpty {
            throw APIError(message: "还没填 API Key，去「我的」里填一次")
        }
        var r = URLRequest(url: url, timeoutInterval: timeout)
        r.httpMethod = method
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        if let json {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        return r
    }

    /// Non-streaming chat for anthropic/gemini channels. System
    /// messages are lifted out; tool-role history (from an earlier
    /// OpenAI channel) is flattened to user text so nothing crashes.
    private func chatText(model: String,
                          messages: [[String: String]]) async throws -> String {
        let system = messages.filter { $0["role"] == "system" }
            .compactMap { $0["content"] }.joined(separator: "\n\n")
        let turns = ChatShaping.normalizeTurns(
            messages.filter { $0["role"] != "system" })
        switch protocolKind {
        case "anthropic":
            var body: [String: Any] = [
                "model": model, "max_tokens": 4096,
                "messages": turns.map { m -> [String: Any] in
                    ["role": m["role"] == "assistant" ? "assistant" : "user",
                     "content": m["content"] ?? ""]
                }]
            if !system.isEmpty { body["system"] = system }
            let req = try rawRequest(
                urlString: anthropicBase + "/messages", method: "POST",
                headers: anthropicHeaders, json: body, timeout: 300)
            let (data, resp) = try await URLSession.shared.data(for: req)
            let obj = try parse(data, resp)
            if (obj["stop_reason"] as? String) == "max_tokens" {
                throw APIError(message: "模型输出被长度上限截断（max_tokens），"
                    + "缩短输入或换模型再试")
            }
            let blocks = obj["content"] as? [[String: Any]] ?? []
            let text = blocks.compactMap { block -> String? in
                (block["type"] as? String) == "text"
                    ? block["text"] as? String : nil
            }.joined()
            guard !text.isEmpty else {
                throw APIError(message: "模型没有返回内容，稍后再试")
            }
            return text
        case "gemini":
            var body: [String: Any] = [
                "contents": turns.map { m -> [String: Any] in
                    ["role": m["role"] == "assistant" ? "model" : "user",
                     "parts": [["text": m["content"] ?? ""]]]
                }]
            if !system.isEmpty {
                body["systemInstruction"] = ["parts": [["text": system]]]
            }
            let bareModel = model.hasPrefix("models/")
                ? String(model.dropFirst("models/".count)) : model
            let req = try rawRequest(
                urlString: geminiBase + "/models/" + bareModel
                    + ":generateContent?key=" + encodedKey,
                method: "POST", headers: [:], json: body, timeout: 300)
            let (data, resp) = try await URLSession.shared.data(for: req)
            let obj = try parse(data, resp)
            if let feedback = obj["promptFeedback"] as? [String: Any],
               let reason = feedback["blockReason"] as? String,
               !reason.isEmpty {
                throw APIError(message: "Gemini 拦截了这次请求（\(reason)），改一下说法再试")
            }
            let candidates = obj["candidates"] as? [[String: Any]] ?? []
            if (candidates.first?["finishReason"] as? String) == "MAX_TOKENS" {
                throw APIError(message: "模型输出被长度上限截断（MAX_TOKENS），"
                    + "缩短输入或换模型再试")
            }
            let content = candidates.first?["content"] as? [String: Any] ?? [:]
            let parts = content["parts"] as? [[String: Any]] ?? []
            let text = parts.compactMap { $0["text"] as? String }.joined()
            guard !text.isEmpty else {
                throw APIError(message: "模型没有返回内容，稍后再试")
            }
            return text
        default:
            throw APIError(message: "未知协议 \(protocolKind)")
        }
    }

    // MARK: Chat (streaming SSE, falls back to plain JSON shape)
    func chatStream(model: String, messages: [[String: String]],
                    onDelta: @escaping (String) -> Void) async throws -> String {
        try await chatStreamAny(
            model: model,
            messages: messages.map { $0 as [String: Any] },
            onDelta: onDelta)
    }

    /// Streaming chat with structured content parts (2.0.2 vision:
    /// text + image_url parts). OpenAI-compatible channels send the
    /// parts as-is (muse-spark vision verified 2026-12-22); other
    /// protocols flatten to text with an attachment note, since their
    /// image block shapes differ per provider.
    func chatStreamAny(model: String, messages: [[String: Any]],
                       onDelta: @escaping (String) -> Void) async throws -> String {
        if protocolKind != "openai" {
            let flat: [[String: String]] = messages.map { m in
                let role = m["role"] as? String ?? "user"
                if let text = m["content"] as? String {
                    return ["role": role, "content": text]
                }
                let parts = m["content"] as? [[String: Any]] ?? []
                var text = parts.compactMap { part -> String? in
                    (part["type"] as? String) == "text"
                        ? part["text"] as? String : nil
                }.joined(separator: "\n")
                let images = parts.filter {
                    ($0["type"] as? String) == "image_url"
                }.count
                if images > 0 {
                    text += "\n（用户附了 \(images) 张参考图，当前渠道协议不支持看图，请按文字描述出方案）"
                }
                return ["role": role, "content": text]
            }
            let text = try await chatText(model: model, messages: flat)
            onDelta(text)
            return text
        }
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
        if protocolKind != "openai" {
            // Tools need an OpenAI-compatible channel (noted in
            // Settings). Degrade to plain chat instead of failing:
            // flatten history to text turns, no tool calls back.
            let flat: [[String: String]] = messages.compactMap { m in
                guard let role = m["role"] as? String else { return nil }
                if role == "tool" {
                    return ["role": "user",
                            "content": "【工具执行结果】\(m["content"] as? String ?? "")"]
                }
                let content = (m["content"] as? String) ?? ""
                if content.isEmpty && role == "assistant" { return nil }
                return ["role": role, "content": content]
            }
            let text = try await chatText(model: model, messages: flat)
            return AgentResponse(text: text, toolCalls: [])
        }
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
        if protocolKind != "openai" {
            return try await chatText(model: model, messages: messages)
        }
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
        try requireOpenAIForGeneration("远程配音")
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

    /// Single image (existing call shape). Extra params are only sent
    /// when non-default so the proven muse-proxy request is unchanged
    /// for a plain generation.
    func generateImage(model: String, prompt: String, aspectRatio: String,
                       referenceData: Data?, referenceURL: String?,
                       size: String? = nil, seed: Int? = nil,
                       negativePrompt: String = "",
                       referenceURLs: [String] = [],
                       extraReferenceData: [Data] = [],
                       onProgress: @escaping (String, Int) -> Void) async throws -> String {
        let urls = try await generateImages(
            model: model, prompt: prompt, aspectRatio: aspectRatio,
            referenceData: referenceData, referenceURL: referenceURL,
            size: size, count: 1, seed: seed,
            negativePrompt: negativePrompt, referenceURLs: referenceURLs,
            extraReferenceData: extraReferenceData, onProgress: onProgress)
        guard let first = urls.first else {
            throw APIError(message: "生图接口没有返回图片地址")
        }
        return first
    }

    /// Count-aware image generation: one submit with n=count; if the
    /// channel returns fewer than requested, the caller tops up with
    /// further calls (Generation.swift). Returns every result URL.
    func generateImages(model: String, prompt: String, aspectRatio: String,
                        referenceData: Data?, referenceURL: String?,
                        size: String? = nil, count: Int = 1,
                        seed: Int? = nil, negativePrompt: String = "",
                        referenceURLs: [String] = [],
                        extraReferenceData: [Data] = [],
                        onTaskID: ((String) -> Void)? = nil,
                        onProgress: @escaping (String, Int) -> Void) async throws -> [String] {
        try requireOpenAIForGeneration("生图")
        let clampedCount = ParamCompat.clampCount(count)
        if let referenceData {
            let submitted = try await submitImageEdit(
                model: model, prompt: prompt, aspectRatio: aspectRatio,
                imageData: referenceData, extraImageData: extraReferenceData,
                size: size, count: clampedCount, seed: seed,
                negativePrompt: negativePrompt)
            if !submitted.urls.isEmpty { return submitted.urls }
            guard let taskID = submitted.taskID else {
                throw APIError(message: "图生图接口没有返回任务 ID")
            }
            onTaskID?(taskID)
            return try await pollAll(path: "/images/tasks/\(taskID)",
                                     onProgress: onProgress) { obj in
                Self.imageURLs(from: obj)
            }
        }
        var body: [String: Any] = ["model": model, "prompt": prompt,
                                   "aspect_ratio": aspectRatio, "async": true]
        var images: [String] = []
        if let referenceURL { images.append(referenceURL) }
        for u in referenceURLs where !images.contains(u) { images.append(u) }
        // Extra subject references ride as data URLs so they are not
        // silently dropped when the primary reference is a URL.
        for data in extraReferenceData {
            images.append(ImageMime.dataURL(data))
        }
        if !images.isEmpty { body["images"] = images }
        if let size, !size.isEmpty { body["size"] = size }
        if clampedCount > 1 { body["n"] = clampedCount }
        if let seed { body["seed"] = seed }
        let negative = negativePrompt
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !negative.isEmpty { body["negative_prompt"] = negative }
        let (data, resp) = try await submitData(
            request("/images/generations", method: "POST", json: body, timeout: 120))
        let obj = try parse(data, resp)
        let direct = Self.imageURLs(from: obj)
        if !direct.isEmpty { return direct }
        guard let taskID = (obj["id"] as? String) ?? (obj["task_id"] as? String) else {
            throw APIError(message: "生图接口没有返回任务 ID")
        }
        onTaskID?(taskID)
        return try await pollAll(path: "/images/tasks/\(taskID)",
                                 onProgress: onProgress) { obj in
            Self.imageURLs(from: obj)
        }
    }

    private func submitImageEdit(model: String, prompt: String, aspectRatio: String,
                                 imageData: Data, extraImageData: [Data] = [],
                                 size: String? = nil, count: Int = 1,
                                 seed: Int? = nil,
                                 negativePrompt: String = "")
        async throws -> (taskID: String?, urls: [String]) {
        var req = try request("/images/edits", method: "POST", timeout: 120)
        let boundary = "beeftv-\(UUID().uuidString)"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        field("model", model); field("prompt", prompt)
        field("aspect_ratio", aspectRatio); field("async", "true")
        if let size, !size.isEmpty { field("size", size) }
        if count > 1 { field("n", String(count)) }
        if let seed { field("seed", String(seed)) }
        let negative = negativePrompt
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !negative.isEmpty { field("negative_prompt", negative) }
        func imagePart(_ data: Data, filename: String) {
            let mime = ImageMime.sniff(data).mime
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"\(filename)\"\r\nContent-Type: \(mime)\r\n\r\n".data(using: .utf8)!)
            body.append(data)
            body.append("\r\n".data(using: .utf8)!)
        }
        imagePart(imageData,
                  filename: "ref.\(ImageMime.sniff(imageData).ext)")
        for (i, extra) in extraImageData.enumerated() {
            imagePart(extra,
                      filename: "ref\(i + 2).\(ImageMime.sniff(extra).ext)")
        }
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)
        req.httpBody = body
        let (data, resp) = try await submitData(req)
        let obj = try parse(data, resp)
        let urls = Self.imageURLs(from: obj)
        if !urls.isEmpty { return (nil, urls) }
        return ((obj["id"] as? String) ?? (obj["task_id"] as? String), [])
    }

    /// 局部重绘: multipart /images/edits with a mask PNG part
    /// (OpenAI shape: transparent = repaint area). Channels that
    /// ignore the mask still return an edit; channels that reject
    /// it surface their error message honestly.
    func editImageWithMask(model: String, prompt: String,
                           aspectRatio: String, imageData: Data,
                           maskData: Data,
                           onProgress: @escaping (String, Int) -> Void)
        async throws -> String {
        try requireOpenAIForGeneration("局部重绘")
        var req = try request("/images/edits", method: "POST", timeout: 120)
        let boundary = "beeftv-\(UUID().uuidString)"
        req.setValue("multipart/form-data; boundary=\(boundary)",
                     forHTTPHeaderField: "Content-Type")
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        func part(_ name: String, _ filename: String,
                  _ mime: String, _ data: Data) {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\nContent-Type: \(mime)\r\n\r\n".data(using: .utf8)!)
            body.append(data)
            body.append("\r\n".data(using: .utf8)!)
        }
        field("model", model); field("prompt", prompt)
        field("aspect_ratio", aspectRatio); field("async", "true")
        part("image", "source.png", "image/png", imageData)
        part("mask", "mask.png", "image/png", maskData)
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)
        req.httpBody = body
        let (data, resp) = try await submitData(req)
        let obj = try parse(data, resp)
        if let url = Self.imageURL(from: obj) { return url }
        guard let taskID = (obj["id"] as? String)
            ?? (obj["task_id"] as? String) else {
            throw APIError(message: "局部重绘接口没有返回任务 ID，"
                + "当前渠道可能不支持蒙版编辑")
        }
        return try await poll(path: "/images/tasks/\(taskID)",
                              onProgress: onProgress) { obj in
            Self.imageURL(from: obj)
        }
    }

    /// 反推提示词: chat completions with an image_url content part
    /// (data URL). Text-only channels/models will error or answer
    /// without seeing the image; the error is surfaced as-is so the
    /// UI can say so honestly instead of inventing a prompt.
    func describeImage(model: String, imageData: Data,
                       instruction: String) async throws -> String {
        guard protocolKind == "openai" else {
            throw APIError(message: "反推提示词需要 OpenAI 兼容渠道的多模态模型，"
                + "当前渠道协议是 \(protocolKind)")
        }
        let dataURL = "data:image/jpeg;base64,"
            + imageData.base64EncodedString()
        let messages: [[String: Any]] = [[
            "role": "user",
            "content": [
                ["type": "text", "text": instruction],
                ["type": "image_url",
                 "image_url": ["url": dataURL]],
            ] as [[String: Any]],
        ]]
        let req = try request("/chat/completions", method: "POST", json: [
            "model": model, "messages": messages, "stream": false,
        ], timeout: 300)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let obj = try parse(data, resp)
        let choices = obj["choices"] as? [[String: Any]] ?? []
        let message = choices.first?["message"] as? [String: Any] ?? [:]
        if let content = message["content"] as? String,
           !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return content.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let parts = message["content"] as? [[String: Any]] {
            let text = parts.compactMap { $0["text"] as? String }.joined()
            if !text.isEmpty { return text }
        }
        throw APIError(message: "模型没有返回反推结果，"
            + "当前文本模型可能看不了图（换多模态模型再试）")
    }

    /// 审片 (direct channel): several frames in one chat request.
    /// Same honesty rule as describeImage — a text-only model
    /// errors or answers blind, and that error is surfaced.
    func describeImages(model: String, imagesData: [Data],
                        instruction: String) async throws -> String {
        guard protocolKind == "openai" else {
            throw APIError(message: "审片需要 OpenAI 兼容渠道的多模态模型，"
                + "当前渠道协议是 \(protocolKind)")
        }
        var content: [[String: Any]] = [
            ["type": "text", "text": instruction],
        ]
        for data in imagesData.prefix(8) {
            content.append([
                "type": "image_url",
                "image_url": ["url": "data:image/jpeg;base64,"
                              + data.base64EncodedString()],
            ])
        }
        let messages: [[String: Any]] = [[
            "role": "user", "content": content,
        ]]
        let req = try request("/chat/completions", method: "POST", json: [
            "model": model, "messages": messages, "stream": false,
        ], timeout: 300)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let obj = try parse(data, resp)
        let choices = obj["choices"] as? [[String: Any]] ?? []
        let message = choices.first?["message"] as? [String: Any] ?? [:]
        if let text = message["content"] as? String,
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let parts = message["content"] as? [[String: Any]] {
            let text = parts.compactMap { $0["text"] as? String }.joined()
            if !text.isEmpty { return text }
        }
        throw APIError(message: "模型没有返回审片结果，"
            + "当前文本模型可能看不了图（换多模态模型再试）")
    }

    static func imageURL(from obj: [String: Any]) -> String? {
        imageURLs(from: obj).first
    }

    static func imageURLs(from obj: [String: Any]) -> [String] {
        var urls: [String] = []
        if let data = obj["data"] as? [[String: Any]] {
            for item in data {
                if let url = item["url"] as? String, !url.isEmpty,
                   !urls.contains(url) {
                    urls.append(url)
                }
            }
        }
        if let url = obj["url"] as? String, !url.isEmpty,
           !urls.contains(url) {
            urls.append(url)
        }
        if let result = obj["result"] as? [String: Any],
           let url = result["url"] as? String, !url.isEmpty,
           !urls.contains(url) {
            urls.append(url)
        }
        if let list = obj["urls"] as? [String] {
            for url in list where !url.isEmpty && !urls.contains(url) {
                urls.append(url)
            }
        }
        return urls
    }

    // MARK: Video generation (submit + poll)
    func generateVideo(model: String, prompt: String, seconds: Int, ratio: String,
                       generateAudio: Bool, referenceURL: String?, referenceData: Data?,
                       seed: Int? = nil, negativePrompt: String = "",
                       referenceMode: String = "reference",
                       lastFrameURL: String? = nil, lastFrameData: Data? = nil,
                       referenceURLs: [String] = [],
                       extraReferenceData: [Data] = [],
                       onTaskID: ((String) -> Void)? = nil,
                       onProgress: @escaping (String, Int) -> Void) async throws -> String {
        try requireOpenAIForGeneration("生视频")
        var body: [String: Any] = ["model": model, "prompt": prompt,
                                   "seconds": ParamCompat.clampVideoSeconds(seconds),
                                   "ratio": ratio,
                                   "generate_audio": generateAudio]
        if let seed { body["seed"] = seed }
        let negative = negativePrompt
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !negative.isEmpty { body["negative_prompt"] = negative }
        let mode = ParamCompat.sanitizeReferenceMode(referenceMode)
        if mode != "reference" { body["reference_mode"] = mode }

        func mediaEntry(_ type: String, data: Data?, url: String?)
            -> [String: Any]? {
            if let data {
                return ["type": type, "url": ImageMime.dataURL(data)]
            }
            if let url, !url.isEmpty { return ["type": type, "url": url] }
            return nil
        }
        var media: [[String: Any]] = []
        switch mode {
        case "none":
            break
        case "first_frame":
            if let e = mediaEntry("first_frame", data: referenceData,
                                  url: referenceURL) { media.append(e) }
        case "last_frame":
            // Explicit last frame wins; fall back to the reference so
            // the user's image is never silently dropped.
            if let e = mediaEntry("last_frame", data: lastFrameData,
                                  url: lastFrameURL)
                ?? mediaEntry("last_frame", data: referenceData,
                              url: referenceURL) {
                media.append(e)
            }
        case "first_last":
            if let e = mediaEntry("first_frame", data: referenceData,
                                  url: referenceURL) { media.append(e) }
            if let e = mediaEntry("last_frame", data: lastFrameData,
                                  url: lastFrameURL) { media.append(e) }
        default:
            // reference / full: subject + reference images together.
            if let e = mediaEntry("reference_image", data: referenceData,
                                  url: referenceURL) { media.append(e) }
            if referenceData != nil, let referenceURL,
               !referenceURL.isEmpty,
               let e = mediaEntry("reference_image", data: nil,
                                  url: referenceURL) {
                // Upstream node image must not be dropped just
                // because a local reference file also exists.
                media.append(e)
            }
            for extra in extraReferenceData {
                if let e = mediaEntry("reference_image", data: extra,
                                      url: nil) { media.append(e) }
            }
            for u in referenceURLs where u != referenceURL {
                if let e = mediaEntry("reference_image", data: nil,
                                      url: u) { media.append(e) }
            }
        }
        if !media.isEmpty { body["media"] = media }
        let (data, resp) = try await submitData(
            request("/videos", method: "POST", json: body, timeout: 120))
        let obj = try parse(data, resp)
        guard let id = (obj["id"] as? String) ?? (obj["task_id"] as? String) else {
            throw APIError(message: "生视频接口没有返回任务 ID")
        }
        onTaskID?(id)
        return try await poll(path: "/videos/\(id)", onProgress: onProgress) { obj in
            if let u = obj["url"] as? String, !u.isEmpty { return u }
            if let u = obj["video_url"] as? String, !u.isEmpty { return u }
            if let d = obj["data"] as? [[String: Any]], let u = d.first?["url"] as? String { return u }
            if let v = obj["video"] as? [String: Any], let u = v["url"] as? String { return u }
            if let r = obj["result"] as? [String: Any], let u = r["url"] as? String { return u }
            return nil
        }
    }

    /// Resume polling a previously submitted task (app was killed
    /// mid-generation; task id persisted on the node). Never
    /// resubmits: a 404 surfaces as uncertain via pollAll, so the
    /// caller marks the node honestly instead of re-charging.
    func resumeTask(kind: NodeKind, taskID: String,
                    onProgress: @escaping (String, Int) -> Void)
        async throws -> [String] {
        try requireOpenAIForGeneration("恢复生成任务")
        switch kind {
        case .image:
            return try await pollAll(path: "/images/tasks/\(taskID)",
                                     onProgress: onProgress) { obj in
                Self.imageURLs(from: obj)
            }
        case .video:
            let url = try await poll(path: "/videos/\(taskID)",
                                     onProgress: onProgress) { obj in
                if let u = obj["url"] as? String, !u.isEmpty { return u }
                if let u = obj["video_url"] as? String, !u.isEmpty { return u }
                if let d = obj["data"] as? [[String: Any]],
                   let u = d.first?["url"] as? String { return u }
                if let v = obj["video"] as? [String: Any],
                   let u = v["url"] as? String { return u }
                if let r = obj["result"] as? [String: Any],
                   let u = r["url"] as? String { return u }
                return nil
            }
            return [url]
        default:
            throw APIError(message: "这类节点没有可恢复的远程任务")
        }
    }

    /// Poll a generation task until completed/failed. ~15 min ceiling.
    private func poll(path: String, onProgress: @escaping (String, Int) -> Void,
                      extract: ([String: Any]) -> String?) async throws -> String {
        let urls = try await pollAll(path: path, onProgress: onProgress) { obj in
            extract(obj).map { [$0] } ?? []
        }
        guard let first = urls.first else {
            throw APIError(message: "任务完成但没有返回结果地址")
        }
        return first
    }

    private func pollAll(path: String, onProgress: @escaping (String, Int) -> Void,
                         extract: ([String: Any]) -> [String]) async throws -> [String] {
        // ~15 min ceiling, 5s interval. Transient poll failures
        // (network drop, 429, 5xx) do NOT fail the generation: the
        // task is already submitted and may be charged, so keep
        // polling through a bounded run of them instead of inviting
        // a duplicate-charge resubmit.
        var consecutivePollFailures = 0
        for _ in 0..<180 {
            do {
                let (data, resp) = try await URLSession.shared.data(for: request(path, timeout: 30))
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 404 {
                    throw APIError(
                        message: "渠道查不到这个任务（\(path)），"
                            + PollLogic.uncertainMarker
                            + "并可能已计费，先去渠道后台核对，不要立即重新生成",
                        uncertain: true)
                }
                let obj = try parse(data, resp)
                consecutivePollFailures = 0
                let status = (obj["status"] as? String) ?? ""
                let progress = PollLogic.progressPercent(
                    number: (obj["progress"] as? NSNumber)?.doubleValue,
                    text: obj["progress"] as? String)
                onProgress(status, progress)
                switch PollLogic.classify(status: status) {
                case "success":
                    let urls = extract(obj)
                    if !urls.isEmpty { return urls }
                    throw APIError(
                        message: "任务完成但没有返回结果地址，"
                            + PollLogic.uncertainMarker
                            + "并可能已计费，先去渠道后台核对结果，不要立即重新生成",
                        uncertain: true)
                case "failure":
                    var detail = obj["error"] as? String
                    if detail == nil,
                       let err = obj["error"] as? [String: Any] {
                        detail = err["message"] as? String
                    }
                    if detail == nil {
                        detail = obj["message"] as? String
                    }
                    throw APIError(message: detail ?? "生成失败，稍后重试",
                                   terminal: true)
                default:
                    break
                }
            } catch let error as APIError
                where error.uncertain || error.terminal {
                throw error
            } catch {
                // Auth failures will not heal by polling.
                if (error as? APIError)?.message.contains("401") == true {
                    throw error
                }
                consecutivePollFailures += 1
                if consecutivePollFailures > 12 {
                    throw APIError(
                        message: "轮询任务状态连续失败（\(path)），任务"
                            + PollLogic.uncertainMarker
                            + "并可能已计费，先别立即重试，网络恢复后去渠道后台核对",
                        uncertain: true)
                }
                onProgress("running", 0)
            }
            try await Task.sleep(nanoseconds: 5_000_000_000)
        }
        throw APIError(
            message: "生成超时（15 分钟，任务 \(path)），任务可能还在服务端跑并已计费，"
                + PollLogic.uncertainMarker
                + "，先去渠道后台核对，不要立即重新生成",
            uncertain: true)
    }
}
