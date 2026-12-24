import Foundation

/// Phase 4 multi-channel models + pricing + generation-parameter
/// compatibility. Pure Foundation logic (no SwiftUI / networking) so the
/// CI self-tests in Tests/main.swift exercise it before every IPA build.
///
/// Security invariant: a channel's API key NEVER lives in this file's
/// JSON. `apiKeyRef` is only the Keychain account id ("channel-<uuid>");
/// the key itself is stored by AppStore/Keychain (Store.swift).

// MARK: - Price row

struct ModelPrice: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var model: String = ""
    var kind: String = "image"        // image / video / text / audio
    var unitPrice: Double = 0
    var currency: String = "CNY"
    var per: String = "image"         // image / second / 1k_tokens

    static let kinds = ["image", "video", "text", "audio"]
    static let pers = ["image", "second", "1k_tokens"]

    static func kindLabel(_ kind: String) -> String {
        switch kind {
        case "image": return "图片"
        case "video": return "视频"
        case "text": return "文本"
        case "audio": return "音频"
        default: return kind
        }
    }
    static func perLabel(_ per: String) -> String {
        switch per {
        case "image": return "每张/条"
        case "second": return "每秒"
        case "1k_tokens": return "每 1k tokens"
        default: return per
        }
    }
    static func defaultPer(forKind kind: String) -> String {
        switch kind {
        case "video", "audio": return "second"
        case "text": return "1k_tokens"
        default: return "image"
        }
    }

    init(id: UUID = UUID(), model: String = "", kind: String = "image",
         unitPrice: Double = 0, currency: String = "CNY",
         per: String? = nil) {
        self.id = id
        self.model = model
        self.kind = ModelPrice.kinds.contains(kind) ? kind : "image"
        self.unitPrice = unitPrice.isFinite ? max(0, unitPrice) : 0
        self.currency = currency.isEmpty ? "CNY" : currency.uppercased()
        self.per = per ?? ModelPrice.defaultPer(forKind: self.kind)
    }

    private enum CodingKeys: String, CodingKey {
        case id, model, kind, unitPrice, currency, per
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil ?? UUID()
        model = (try? c.decodeIfPresent(String.self, forKey: .model)) ?? nil ?? ""
        let rawKind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? nil ?? "image"
        kind = ModelPrice.kinds.contains(rawKind) ? rawKind : "image"
        let rawPrice = (try? c.decodeIfPresent(Double.self, forKey: .unitPrice)) ?? nil ?? 0
        unitPrice = rawPrice.isFinite ? max(0, rawPrice) : 0
        let rawCurrency = (try? c.decodeIfPresent(String.self, forKey: .currency)) ?? nil ?? "CNY"
        currency = rawCurrency.isEmpty ? "CNY" : rawCurrency.uppercased()
        per = (try? c.decodeIfPresent(String.self, forKey: .per)) ?? nil
            ?? ModelPrice.defaultPer(forKind: kind)
    }
}

// MARK: - Channel

struct ModelChannel: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var baseURL: String
    /// Keychain account id only — never the key itself.
    var apiKeyRef: String
    var textModel: String = ""
    var imageModel: String = ""
    var videoModel: String = ""
    var audioModel: String = ""
    /// openai (full: chat+tools+image+video+audio) / gemini / anthropic
    /// (chat request shaping only; tools need an OpenAI-compatible channel).
    var protocolKind: String = "openai"
    var enabled: Bool = true
    var prices: [ModelPrice] = []

    static let protocols = ["openai", "gemini", "anthropic"]
    static func protocolLabel(_ kind: String) -> String {
        switch kind {
        case "gemini": return "Gemini"
        case "anthropic": return "Anthropic"
        default: return "OpenAI 兼容"
        }
    }
    static func sanitizedProtocol(_ raw: String) -> String {
        protocols.contains(raw) ? raw : "openai"
    }
    static func keyRef(for id: UUID) -> String { "channel-\(id.uuidString)" }

    init(id: UUID = UUID(), name: String, baseURL: String,
         apiKeyRef: String = "", textModel: String = "",
         imageModel: String = "", videoModel: String = "",
         audioModel: String = "", protocolKind: String = "openai",
         enabled: Bool = true, prices: [ModelPrice] = []) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.apiKeyRef = apiKeyRef.isEmpty
            ? ModelChannel.keyRef(for: id) : apiKeyRef
        self.textModel = textModel
        self.imageModel = imageModel
        self.videoModel = videoModel
        self.audioModel = audioModel
        self.protocolKind = ModelChannel.sanitizedProtocol(protocolKind)
        self.enabled = enabled
        self.prices = prices
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, baseURL, apiKeyRef, textModel, imageModel
        case videoModel, audioModel, protocolKind, enabled, prices
    }

    /// decodeIfPresent everywhere: a channel saved by an older build (or
    /// hand-edited JSON missing fields) still loads with sane defaults,
    /// and apiKeyRef is re-derived from the id when absent.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil ?? UUID()
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil ?? "未命名渠道"
        baseURL = (try? c.decodeIfPresent(String.self, forKey: .baseURL)) ?? nil ?? ""
        let ref = (try? c.decodeIfPresent(String.self, forKey: .apiKeyRef)) ?? nil ?? ""
        apiKeyRef = ref.isEmpty ? ModelChannel.keyRef(for: id) : ref
        textModel = (try? c.decodeIfPresent(String.self, forKey: .textModel)) ?? nil ?? ""
        imageModel = (try? c.decodeIfPresent(String.self, forKey: .imageModel)) ?? nil ?? ""
        videoModel = (try? c.decodeIfPresent(String.self, forKey: .videoModel)) ?? nil ?? ""
        audioModel = (try? c.decodeIfPresent(String.self, forKey: .audioModel)) ?? nil ?? ""
        protocolKind = ModelChannel.sanitizedProtocol(
            (try? c.decodeIfPresent(String.self, forKey: .protocolKind)) ?? nil ?? "openai")
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? nil ?? true
        prices = (try? c.decodeIfPresent([ModelPrice].self, forKey: .prices)) ?? nil ?? []
    }

    func model(forKind kind: String) -> String {
        switch kind {
        case "image": return imageModel
        case "video": return videoModel
        case "audio": return audioModel
        default: return textModel
        }
    }

    /// Price row for a kind: exact model-name match first, then any row
    /// of that kind (user may price by kind without naming the model).
    /// Rows with a non-positive price count as "not priced".
    func price(forKind kind: String) -> ModelPrice? {
        let rows = prices.filter { $0.kind == kind && $0.unitPrice > 0 }
        let wanted = model(forKind: kind)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !wanted.isEmpty,
           let exact = rows.first(where: {
               $0.model.trimmingCharacters(in: .whitespacesAndNewlines) == wanted
           }) {
            return exact
        }
        // Only an exact-model row or a deliberately model-less
        // (per-kind) row may price this model. Falling back to a
        // different model's row would invent a quote.
        return rows.first(where: {
            $0.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        })
    }
}

// MARK: - Built-in presets

struct ChannelPreset: Identifiable, Equatable {
    var id: String
    var name: String
    var baseURL: String
    var protocolKind: String = "openai"
    var textModel: String = ""
    var imageModel: String = ""
    var videoModel: String = ""
    var audioModel: String = ""
    var note: String = ""

    func makeChannel() -> ModelChannel {
        ModelChannel(name: name, baseURL: baseURL,
                     textModel: textModel, imageModel: imageModel,
                     videoModel: videoModel, audioModel: audioModel,
                     protocolKind: protocolKind)
    }
}

enum ChannelPresets {
    /// Only publicly well-known base URLs / model names are filled in;
    /// the rest are name-only placeholders the user completes. No preset
    /// carries a price — prices are per-account and user-entered.
    static let all: [ChannelPreset] = [
        ChannelPreset(id: "muse-proxy", name: "我的反代",
                      baseURL: "https://muse.7myz.cn/v1",
                      textModel: "muse-spark",
                      imageModel: "muse-image-2.0",
                      videoModel: "muse-video-2.0",
                      note: "自建 muse 反代，文本/生图/生视频全通"),
        ChannelPreset(id: "openai", name: "OpenAI",
                      baseURL: "https://api.openai.com/v1",
                      textModel: "gpt-4o", imageModel: "gpt-image-1",
                      audioModel: "tts-1"),
        ChannelPreset(id: "gemini", name: "Gemini",
                      baseURL: "https://generativelanguage.googleapis.com/v1beta",
                      protocolKind: "gemini",
                      textModel: "gemini-2.5-flash",
                      note: "原生 Gemini 协议（助手工具需 OpenAI 兼容渠道）"),
        ChannelPreset(id: "anthropic", name: "Anthropic",
                      baseURL: "https://api.anthropic.com",
                      protocolKind: "anthropic",
                      note: "原生 Anthropic 协议，模型名自己填（助手工具需 OpenAI 兼容渠道）"),
        ChannelPreset(id: "volcengine-ark", name: "火山方舟",
                      baseURL: "https://ark.cn-beijing.volces.com/api/v3",
                      note: "豆包/Seedream/Seedance 模型名按控制台填"),
        ChannelPreset(id: "deepseek", name: "DeepSeek",
                      baseURL: "https://api.deepseek.com",
                      textModel: "deepseek-chat"),
        ChannelPreset(id: "kimi", name: "Kimi（月之暗面）",
                      baseURL: "https://api.moonshot.cn/v1",
                      textModel: "moonshot-v1-8k"),
        ChannelPreset(id: "zhipu", name: "智谱",
                      baseURL: "https://open.bigmodel.cn/api/paas/v4",
                      textModel: "glm-4-flash"),
        ChannelPreset(id: "siliconflow", name: "硅基流动",
                      baseURL: "https://api.siliconflow.cn/v1",
                      note: "模型名从「拉取模型列表」里选"),
        ChannelPreset(id: "openrouter", name: "OpenRouter",
                      baseURL: "https://openrouter.ai/api/v1",
                      note: "模型名从「拉取模型列表」里选"),
        ChannelPreset(id: "kling", name: "可灵 Kling",
                      baseURL: "",
                      note: "占位：Base URL 和模型名自己填"),
        ChannelPreset(id: "seedream", name: "Seedream / 即梦",
                      baseURL: "",
                      note: "占位：也可在火山方舟渠道里直接填模型名"),
        ChannelPreset(id: "custom", name: "自定义渠道",
                      baseURL: "",
                      note: "OpenAI 兼容接口，地址和模型名自己填"),
    ]
}

// MARK: - Legacy migration shape (pure; Store does the Keychain copy)

enum ChannelMigration {
    /// First-launch migration: the pre-Phase-4 single baseURL/models
    /// become channel 1. The key itself is copied by Store from the
    /// legacy Keychain account into apiKeyRef's account.
    static func migratedChannel(baseURL: String, textModel: String,
                                imageModel: String, videoModel: String,
                                audioModel: String) -> ModelChannel {
        ModelChannel(name: "我的反代", baseURL: baseURL,
                     textModel: textModel, imageModel: imageModel,
                     videoModel: videoModel, audioModel: audioModel,
                     protocolKind: "openai")
    }
}

// MARK: - Pricing

enum Pricing {
    /// Estimate a generation batch against a channel's price table.
    /// - amount: sum of the priced part only; nil when nothing is priced.
    /// - unknown: one line per unpriced kind (never silently dropped —
    ///   desktop parity: 算不出单列）.
    /// - lines: human-readable breakdown; when no price table applies,
    ///   falls back to the token/second estimate, clearly labelled.
    static func estimate(images: Int, videos: Int, avgSeconds: Int,
                         textTokens: Int = 0, audioSeconds: Int = 0,
                         channel: ModelChannel?)
        -> (amount: Double?, currency: String, lines: [String],
            unknown: [String]) {
        let imageCount = max(0, images)
        let videoCount = max(0, videos)
        let seconds = max(0, avgSeconds)
        let tokens = max(0, textTokens)
        var lines: [String] = []
        var unknown: [String] = []
        var amount: Double? = nil
        var currency = "CNY"

        func add(kind: String, quantity: Double, quantityText: String) {
            guard quantity > 0 else { return }
            guard let channel, let price = channel.price(forKind: kind) else {
                let model = channel?.model(forKind: kind) ?? ""
                unknown.append(model.isEmpty
                    ? "\(ModelPrice.kindLabel(kind))未设单价"
                    : "\(ModelPrice.kindLabel(kind))模型 \(model) 未设单价")
                return
            }
            let cost: Double?
            switch (kind, price.per) {
            case (_, "image"), (_, "video"), (_, "item"):
                // Per-item pricing (per 张 / per 条）.
                cost = kind == "text" ? nil : price.unitPrice * quantity
            case ("video", "second"), ("audio", "second"):
                cost = price.unitPrice * quantity * Double(seconds)
            case ("text", "1k_tokens"):
                cost = price.unitPrice * quantity / 1000
            case ("text", "token"):
                cost = price.unitPrice * quantity
            default:
                cost = nil
            }
            guard let cost else {
                unknown.append("\(ModelPrice.kindLabel(kind))单价单位（\(price.per)）算不了")
                return
            }
            if amount == nil {
                amount = 0
                currency = price.currency
            } else if price.currency != currency {
                unknown.append("\(ModelPrice.kindLabel(kind))币种 \(price.currency) 与 \(currency) 不一致，未计入合计")
                return
            }
            amount = (amount ?? 0) + cost
            let modelText = price.model.isEmpty
                ? ModelPrice.kindLabel(kind) : price.model
            lines.append("\(modelText)：\(quantityText) × "
                + "\(formatMoney(price.unitPrice, currency: price.currency))/\(ModelPrice.perLabel(price.per))"
                + " = \(formatMoney(cost, currency: price.currency))")
        }

        func addAudio(seconds audioSecs: Int) {
            guard let channel, let price = channel.price(forKind: "audio") else {
                let model = channel?.model(forKind: "audio") ?? ""
                unknown.append(model.isEmpty
                    ? "音频未设单价" : "音频模型 \(model) 未设单价")
                return
            }
            let cost: Double?
            switch price.per {
            case "second": cost = price.unitPrice * Double(audioSecs)
            case "image", "item", "video": cost = price.unitPrice
            default: cost = nil
            }
            guard let cost else {
                unknown.append("音频单价单位（\(price.per)）算不了")
                return
            }
            if amount == nil {
                amount = 0
                currency = price.currency
            } else if price.currency != currency {
                unknown.append("音频币种 \(price.currency) 与 \(currency) 不一致，未计入合计")
                return
            }
            amount = (amount ?? 0) + cost
            let modelText = price.model.isEmpty ? "音频" : price.model
            lines.append("\(modelText)：\(audioSecs)s × "
                + "\(formatMoney(price.unitPrice, currency: price.currency))/\(ModelPrice.perLabel(price.per))"
                + " = \(formatMoney(cost, currency: price.currency))")
        }

        add(kind: "image", quantity: Double(imageCount),
            quantityText: "\(imageCount) 张")
        add(kind: "video", quantity: Double(videoCount),
            quantityText: "\(videoCount) 条 × \(seconds)s")
        add(kind: "text", quantity: Double(tokens),
            quantityText: "\(tokens) tokens")
        if audioSeconds > 0 {
            addAudio(seconds: max(0, audioSeconds))
        }

        if amount == nil {
            // No usable price table: token/second estimate fallback,
            // same calibration as QuoteEstimate (AgentTools.swift).
            let estSeconds = imageCount * 30 + videoCount * (60 + seconds * 5)
            let estTokens = imageCount * 2000 + videoCount * seconds * 4000
            lines.append("估算：\(imageCount) 张图 + \(videoCount) 条视频（均 \(seconds)s）"
                + (audioSeconds > 0 ? " + 音频 \(audioSeconds)s" : "") + "，"
                + "约 \(estSeconds) 秒、约 \(estTokens) tokens"
                + "（渠道未设单价，估算值非实际计费）")
        } else if !unknown.isEmpty {
            lines.append("已设单价部分合计 \(formatMoney(amount ?? 0, currency: currency))，另有未计价项见下")
        }
        return (amount, currency, lines, unknown)
    }

    static func formatMoney(_ amount: Double, currency: String) -> String {
        let symbol: String
        switch currency.uppercased() {
        case "CNY", "RMB": symbol = "¥"
        case "USD": symbol = "$"
        case "EUR": symbol = "€"
        default: symbol = currency.uppercased() + " "
        }
        return symbol + String(format: "%.2f", amount)
    }

    /// One-line price badge for a single node in the editor / canvas.
    static func nodeLine(kind: String, count: Int, seconds: Int,
                         channel: ModelChannel?) -> String {
        let result = estimate(images: kind == "image" ? max(1, count) : 0,
                              videos: kind == "video" ? 1 : 0,
                              avgSeconds: seconds,
                              audioSeconds: kind == "audio"
                                  ? max(1, seconds) : 0,
                              channel: channel)
        let channelName = channel?.name ?? "未选渠道"
        if let amount = result.amount {
            var line = "预计 \(formatMoney(amount, currency: result.currency))"
                + "（\(channelName) 单价）"
            if !result.unknown.isEmpty {
                line += "，另有未计价项"
            }
            return line
        }
        return "未设单价（\(channelName)），生成前可在「我的 → 渠道」填价格表"
    }

    /// Summary line combining money (when priced) with the estimate.
    static func summary(images: Int, videos: Int, avgSeconds: Int,
                        audioSeconds: Int = 0,
                        channel: ModelChannel?) -> String {
        let result = estimate(images: images, videos: videos,
                              avgSeconds: avgSeconds,
                              audioSeconds: audioSeconds,
                              channel: channel)
        var parts = result.lines
        if let amount = result.amount {
            parts.append("合计预计 \(formatMoney(amount, currency: result.currency))"
                + "（按渠道「\(channel?.name ?? "")」单价估算，非实际账单）")
        }
        if !result.unknown.isEmpty {
            parts.append("未计价：" + result.unknown.joined(separator: "；"))
        }
        return parts.joined(separator: "\n")
    }
}

// MARK: - Generation parameter compatibility

enum ParamCompat {
    static let aspectOptions = ["9:16", "16:9", "1:1", "4:3", "3:4",
                                "21:9", "2:3", "3:2", "4:5", "5:4"]
    /// Assistant composer ratio picker (2.0.2): desktop primary set
    /// (16:9 / 9:16 / 4:3 / 3:4 / 1:1) + 21:9, phone-first order.
    /// Node editor / timeline keep the full aspectOptions set above.
    static let composerRatios: [(value: String, label: String)] = [
        ("9:16", "竖屏"), ("16:9", "横屏"), ("1:1", "方形"),
        ("3:4", "竖版"), ("4:3", "横版"), ("21:9", "电影"),
    ]
    static func aspectLabel(_ raw: String) -> String {
        composerRatios.first(where: { $0.value == raw })?.label ?? ""
    }
    /// "9:16 竖屏" display form used in prompts and confirm UI.
    static func aspectDisplay(_ raw: String) -> String {
        let v = sanitizeAspect(raw)
        let label = aspectLabel(v)
        return label.isEmpty ? v : "\(v) \(label)"
    }
    static let imageSizeOptions = ["0.5K", "1K", "2K", "4K", "8K"]
    static let referenceModes = ["none", "reference", "first_frame",
                                 "last_frame", "first_last", "full"]
    static let cameraMoves = ["", "固定", "推近", "拉远", "左摇",
                              "右摇", "环绕", "升降"]

    static func referenceModeLabel(_ mode: String) -> String {
        switch mode {
        case "none": return "无参考"
        case "first_frame": return "首帧"
        case "last_frame": return "尾帧"
        case "first_last": return "首尾帧"
        case "full": return "全能参考"
        default: return "参考图"
        }
    }
    static func cameraMoveLabel(_ move: String) -> String {
        move.isEmpty ? "不指定" : move
    }

    static func sanitizeAspect(_ raw: String) -> String {
        let v = raw.replacingOccurrences(of: "：", with: ":")
            .trimmingCharacters(in: .whitespaces)
        return aspectOptions.contains(v) ? v : "9:16"
    }
    static func sanitizeImageSize(_ raw: String) -> String {
        let v = raw.trimmingCharacters(in: .whitespaces).uppercased()
        return imageSizeOptions.contains(v) ? v : "2K"
    }
    static func sanitizeReferenceMode(_ raw: String) -> String {
        referenceModes.contains(raw) ? raw : "reference"
    }
    static func sanitizeCameraMove(_ raw: String) -> String {
        cameraMoves.contains(raw) ? raw : ""
    }
    static func clampCount(_ raw: Int) -> Int { max(1, min(9, raw)) }
    static func clampVideoSeconds(_ raw: Int) -> Int {
        max(4, min(30, raw))
    }
    /// Seeds ride in JSON / form fields; keep them in the range
    /// every channel accepts and safe to offset per top-up attempt.
    static func sanitizeSeed(_ raw: Int?) -> Int? {
        guard let raw else { return nil }
        return max(0, min(2_147_483_000, raw))
    }

    /// Long-edge pixel size for a K tier.
    static func longEdge(forImageSize size: String) -> Int {
        switch sanitizeImageSize(size) {
        case "0.5K": return 512
        case "1K": return 1024
        case "4K": return 4096
        case "8K": return 8192
        default: return 2048
        }
    }

    /// "1152x2048"-style size string for an aspect + K tier, rounded to
    /// a multiple of 8 (most image APIs reject odd dimensions).
    static func sizeString(imageSize: String, aspect: String) -> String {
        let parts = sanitizeAspect(aspect).split(separator: ":")
        let wRatio = Double(parts.first ?? "9") ?? 9
        let hRatio = Double(parts.last ?? "16") ?? 16
        let edge = Double(longEdge(forImageSize: imageSize))
        let width: Double
        let height: Double
        if wRatio >= hRatio {
            width = edge
            height = edge * hRatio / wRatio
        } else {
            height = edge
            width = edge * wRatio / hRatio
        }
        func rounded(_ v: Double) -> Int {
            max(8, Int((v / 8).rounded()) * 8)
        }
        return "\(rounded(width))x\(rounded(height))"
    }

    /// Camera-move / lens suffix appended to a video prompt. Empty when
    /// the user specified neither (prompt passes through untouched).
    static func cameraPromptSuffix(move: String, focalLength: String) -> String {
        var parts: [String] = []
        let m = sanitizeCameraMove(move)
        if !m.isEmpty { parts.append("运镜：\(m)") }
        let focal = focalLength.trimmingCharacters(in: .whitespacesAndNewlines)
        if !focal.isEmpty { parts.append("焦距/光圈：\(focal)") }
        guard !parts.isEmpty else { return "" }
        return "\n（" + parts.joined(separator: "，") + "）"
    }
}


// MARK: - Poll / failure classification (desktop uncertain-submit parity)

enum PollLogic {
    /// Marker written into a node's errorMessage when a submit may
    /// have reached the channel (timeout / transport drop after the
    /// request left the phone). Batch retry must skip these: a blind
    /// resubmit can charge twice (upstream generation-error.ts
    /// submission_uncertain / blockManualRetry).
    static let uncertainMarker = "可能已提交"

    static func classify(status raw: String) -> String {
        switch raw.lowercased().trimmingCharacters(in: .whitespaces) {
        case "completed", "succeeded", "success", "done", "finished":
            return "success"
        case "failed", "error", "cancelled", "canceled", "expired",
             "timeout", "timed_out", "rejected", "aborted":
            return "failure"
        default:
            // queued / pending / processing / in_progress / running /
            // unknown-but-not-terminal: keep polling until ceiling.
            return "pending"
        }
    }

    static func isUncertain(errorMessage: String?) -> Bool {
        errorMessage?.contains(uncertainMarker) == true
    }

    /// Progress as 0...100 from percent ints, 0...1 fractions, or
    /// "45%" strings. Exactly 1 stays 1 (percent), fractions are < 1.
    static func progressPercent(number: Double?, text: String?) -> Int {
        if let number, number.isFinite {
            if number > 0, number < 1 { return Int((number * 100).rounded()) }
            return max(0, min(100, Int(number.rounded())))
        }
        if let text {
            let cleaned = text.replacingOccurrences(of: "%", with: "")
                .trimmingCharacters(in: .whitespaces)
            if let value = Double(cleaned) {
                return progressPercent(number: value, text: nil)
            }
        }
        return 0
    }
}

// MARK: - Non-OpenAI chat turn shaping

enum ChatShaping {
    /// Anthropic and Gemini both require alternating roles starting
    /// with the user and reject empty turns. Flattened tool history
    /// produces user-after-user and empty assistant turns, so merge
    /// consecutive same-role turns, drop empties, and drop a leading
    /// assistant turn (its context is unusable without a prompt).
    static func normalizeTurns(_ turns: [[String: String]])
        -> [[String: String]] {
        var out: [[String: String]] = []
        for turn in turns {
            let role = turn["role"] == "assistant" ? "assistant" : "user"
            let content = (turn["content"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if content.isEmpty { continue }
            if out.isEmpty, role == "assistant" { continue }
            if var last = out.last, last["role"] == role {
                last["content"] = (last["content"] ?? "") + "\n\n" + content
                out[out.count - 1] = last
            } else {
                out.append(["role": role, "content": content])
            }
        }
        if out.isEmpty {
            out = [["role": "user", "content": "（继续）"]]
        }
        return out
    }
}

// MARK: - Image payload sniffing

enum ImageMime {
    /// (mime, file extension) from magic bytes, so a PNG reference
    /// is not uploaded labelled image/jpeg.
    static func sniff(_ data: Data) -> (mime: String, ext: String) {
        let head = [UInt8](data.prefix(12))
        if head.count >= 4, head[0] == 0x89, head[1] == 0x50,
           head[2] == 0x4E, head[3] == 0x47 {
            return ("image/png", "png")
        }
        if head.count >= 3, head[0] == 0xFF, head[1] == 0xD8,
           head[2] == 0xFF {
            return ("image/jpeg", "jpg")
        }
        if head.count >= 4, head[0] == 0x47, head[1] == 0x49,
           head[2] == 0x46 {
            return ("image/gif", "gif")
        }
        if head.count >= 12, head[0] == 0x52, head[1] == 0x49,
           head[8] == 0x57, head[9] == 0x45 {
            return ("image/webp", "webp")
        }
        return ("image/jpeg", "jpg")
    }

    static func dataURL(_ data: Data) -> String {
        "data:\(sniff(data).mime);base64,\(data.base64EncodedString())"
    }
}

enum ChannelLogic {
    /// Dedupe a fetched model list, preserving channel order and
    /// dropping blanks (some channels repeat ids per capability).
    static func dedupeModels(_ models: [String]) -> [String] {
        var seen = Set<String>()
        return models.compactMap { model in
            let trimmed = model.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !seen.contains(trimmed) else {
                return nil
            }
            seen.insert(trimmed)
            return trimmed
        }
    }
}
