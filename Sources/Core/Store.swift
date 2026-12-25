import Foundation
import SwiftUI
import Security

// MARK: - Keychain (API key lives here only)
enum Keychain {
    private static let service = "cn.7myz.beeftv"
    /// Pre-Phase-4 single-key account; migrated into channel-<uuid>.
    static let legacyAccount = "api-key"
    static func save(_ value: String) { save(value, account: legacyAccount) }
    static func save(_ value: String, account: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
        if value.isEmpty { return }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
    static func load() -> String { load(account: legacyAccount) }
    static func load(account: String) -> String {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
    static func delete(account: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Crash self-report
enum CrashReporter {
    static var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("last-crash.txt")
    }
    private static var previousHandler: NSUncaughtExceptionHandler?
    static func install() {
        // Chain any previous handler instead of replacing it.
        // Note: this catches NSExceptions only; Swift fatal errors
        // and signals do not produce a report (UI says so honestly).
        // The handler is a C function pointer: it must capture nothing,
        // so the previous handler lives in a static, not a local.
        previousHandler = NSGetUncaughtExceptionHandler()
        NSSetUncaughtExceptionHandler { ex in
            let text = "\(Date())\n\(ex.name.rawValue)\n\(ex.reason ?? "")\n" +
                ex.callStackSymbols.joined(separator: "\n")
            try? text.write(to: CrashReporter.fileURL, atomically: true, encoding: .utf8)
            CrashReporter.previousHandler?(ex)
        }
    }
    static var lastCrash: String? {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8),
              !text.trimmingCharacters(
                  in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return text
    }
    static func clear() { try? FileManager.default.removeItem(at: fileURL) }
}

/// Timeline export lifecycle, rendered by TimelineView + chat cards.
/// The export itself runs in TimelineExport.swift.
enum ExportState: Equatable {
    case idle
    case running(progress: Double)          // 0...1
    case done(url: URL, warnings: [String])
    case failed(message: String)

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }
}

// MARK: - App store
@MainActor
final class AppStore: ObservableObject {
    @Published var projects: [Project] = []
    @Published var currentProjectID: UUID? {
        didSet {
            if let currentProjectID {
                UserDefaults.standard.set(
                    currentProjectID.uuidString,
                    forKey: "currentProjectID")
            } else {
                UserDefaults.standard.removeObject(
                    forKey: "currentProjectID")
            }
        }
    }
    /// Last persistence failure, surfaced in Settings instead of
    /// silently losing every save.
    @Published var lastSaveError: String? = nil
    /// Phase 4 channels. baseURL/textModel/.../apiKey below are the
    /// ACTIVE channel's mirror: existing call sites keep working, edits
    /// sync back into the channel, switchChannel reloads the mirror.
    /// Channel JSON (UserDefaults) holds apiKeyRef only, never keys.
    @Published var channels: [ModelChannel] = []
    @Published var activeChannelID: UUID? = nil
    /// True while switchChannel/applyActiveChannel writes the mirror,
    /// so didSet does not write the new channel's values into the old
    /// channel or re-save (possibly empty) keys over stored ones.
    private var applyingChannel = false
    @Published var baseURL: String {
        didSet {
            UserDefaults.standard.set(baseURL, forKey: "baseURL")
            syncActiveChannel { $0.baseURL = baseURL }
        }
    }
    @Published var textModel: String {
        didSet {
            UserDefaults.standard.set(textModel, forKey: "textModel")
            syncActiveChannel { $0.textModel = textModel }
        }
    }
    @Published var imageModel: String {
        didSet {
            UserDefaults.standard.set(imageModel, forKey: "imageModel")
            syncActiveChannel { $0.imageModel = imageModel }
        }
    }
    @Published var videoModel: String {
        didSet {
            UserDefaults.standard.set(videoModel, forKey: "videoModel")
            syncActiveChannel { $0.videoModel = videoModel }
        }
    }
    /// 配音模型：默认空 = 本机语音合成（代理 /models 无音频模型，2026-12-22 实测）。
    /// 填了才走远程 POST /audio/speech。
    @Published var audioModel: String {
        didSet {
            UserDefaults.standard.set(audioModel, forKey: "audioModel")
            syncActiveChannel { $0.audioModel = audioModel }
        }
    }
    /// 批量生成进度（画布批量条渲染）；队列本体在 Generation.swift 维护。
    @Published var batchSummary: BatchSummary? = nil
    var batchItems: [BatchItem] = []
    var batchProjectID: UUID? = nil
    var batchCancelled = false
    var batchLoopRunning = false
    @Published var apiKey: String {
        didSet {
            guard !applyingChannel else { return }
            if let ref = activeChannel?.apiKeyRef {
                Keychain.save(apiKey, account: ref)
            } else {
                Keychain.save(apiKey)
            }
        }
    }
    @Published var generatingNodeIDs: Set<UUID> = []
    /// 助手建完分镜后请求画布把镜头对准新节点（跨 Tab 共享状态）
    @Published var canvasFocusIDs: [UUID] = []
    @Published var canvasFocusToken = 0
    /// 时间线导出状态（TimelineView 进度条 / 完成分享）。
    /// Phase 5: agent export_project / share requests surface here;
    /// RootView presents the system share sheet for this file.
    @Published var pendingShareURL: URL? = nil
    @Published var exportState: ExportState = .idle
    @Published var exportProjectID: UUID? = nil
    var exportTask: Task<Void, Never>? = nil
    var activeExporter: TimelineExporter? = nil
    /// Phase 6 skills / workflows / cases. Custom skills and
    /// workflow templates persist as JSON in UserDefaults; builtin
    /// catalogs live in Skills.swift. Glue in SkillsRuntime.swift.
    @Published var customSkills: [SkillDef] = []
    @Published var enabledSkillIDs: Set<String> = []
    @Published var activeSkillID: String? = nil
    @Published var customWorkflows: [WorkflowTemplate] = []
    /// 案例「让 Agent 照着做」: text the assistant composer should
    /// adopt; RootView switches to the assistant tab, AssistantView
    /// consumes and clears it.
    @Published var pendingAssistantInput: String? = nil
    /// 2.0.2 assistant composer 画幅 (persisted; flows into plan,
    /// nodes, batch and timeline default). Sanitized on set.
    @Published var composerAspect: String = "9:16" {
        didSet {
            let v = ParamCompat.sanitizeAspect(composerAspect)
            if v != composerAspect { composerAspect = v; return }
            UserDefaults.standard.set(v, forKey: "composerAspect")
        }
    }
    /// Reference image files attached in the assistant composer for
    /// the current conversation; agent workspace挂到新建节点上.
    var agentReferenceFiles: [String] = []
    /// 导入同款画布 / 应用工作流 from a tab without a navigation
    /// path: RootView opens this project's canvas and clears it.
    @Published var pendingOpenProjectID: UUID? = nil
    /// 分组即工作流 run progress (canvas bar / skills page).
    @Published var workflowRun: WorkflowRunProgress? = nil
    var workflowRunTask: Task<Void, Never>? = nil
    var workflowRunCancelled = false
    /// Phase 7 backend service (server/beeftv_backend.py). URL in
    /// UserDefaults, token in Keychain account "backend-token";
    /// capabilities cached from the last /health. Glue in
    /// BackendRuntime.swift.
    @Published var backendURL: String = "https://beeftv.7myz.cn" {
        didSet {
            UserDefaults.standard.set(backendURL, forKey: "backendURL")
            // Capabilities/status belong to the old endpoint.
            if oldValue != backendURL {
                backendCapabilities = nil
                backendStatus = nil
            }
        }
    }
    @Published var backendToken: String = "" {
        didSet {
            Keychain.save(backendToken, account: "backend-token")
            if oldValue != backendToken {
                backendCapabilities = nil
                backendStatus = nil
            }
        }
    }
    @Published var backendCapabilities: BackendCapabilities? = nil
    @Published var backendStatus: String? = nil
    /// Cloud-sync bookkeeping per project id: last synced server
    /// revision + epoch stamp (dirty = edited after the stamp).
    @Published var syncRevisions: [String: Int] = [:] {
        didSet { UserDefaults.standard.set(syncRevisions,
                                           forKey: "syncRevisions") }
    }
    @Published var syncStamps: [String: Double] = [:] {
        didSet { UserDefaults.standard.set(syncStamps,
                                           forKey: "syncStamps") }
    }
    /// Phase 7 external MCP servers (tokens in Keychain per server).
    @Published var mcpServers: [MCPServerConfig] = [] {
        didSet {
            if let data = try? JSONEncoder().encode(mcpServers) {
                UserDefaults.standard.set(data, forKey: "mcpServersJSON")
            }
        }
    }

    var backendConfig: BackendConfig {
        BackendConfig(baseURL: backendURL)
    }
    var backendClient: BackendClient {
        BackendClient(config: backendConfig, token: backendToken)
    }
    var backendConfigured: Bool { backendConfig.isConfigured }
    func mcpToken(for server: MCPServerConfig) -> String {
        Keychain.load(account: server.tokenRef)
    }
    func setMCPToken(_ token: String, for server: MCPServerConfig) {
        Keychain.save(token, account: server.tokenRef)
    }
    func requestCanvasFocus(ids: [UUID]) {
        canvasFocusIDs = ids
        canvasFocusToken += 1
    }

    private var saveTask: Task<Void, Never>?

    init() {
        let d = UserDefaults.standard
        let legacyBase = (d.string(forKey: "baseURL")?.isEmpty == false)
            ? d.string(forKey: "baseURL")! : "https://muse.7myz.cn/v1"
        let legacyText = d.string(forKey: "textModel") ?? "muse-spark"
        let legacyImage = d.string(forKey: "imageModel") ?? "muse-image-2.0"
        let legacyVideo = d.string(forKey: "videoModel") ?? "muse-video-2.0"
        let legacyAudio = d.string(forKey: "audioModel") ?? ""
        let legacyKey = Keychain.load()

        var loadedChannels: [ModelChannel] = []
        if let data = d.data(forKey: "channelsJSON"),
           let decoded = try? JSONDecoder().decode(
               [ModelChannel].self, from: data) {
            loadedChannels = decoded
        }
        if loadedChannels.isEmpty {
            // First Phase-4 launch: existing single-channel config
            // becomes channel 1「我的反代」; copy (not move) its key
            // into the per-channel Keychain account, verifying the
            // copy, and fall back to the legacy account if it fails.
            var migrated = ChannelMigration.migratedChannel(
                baseURL: legacyBase, textModel: legacyText,
                imageModel: legacyImage, videoModel: legacyVideo,
                audioModel: legacyAudio)
            if !legacyKey.isEmpty {
                Keychain.save(legacyKey, account: migrated.apiKeyRef)
                if Keychain.load(account: migrated.apiKeyRef) != legacyKey {
                    migrated.apiKeyRef = Keychain.legacyAccount
                }
            }
            loadedChannels = [migrated]
        }
        // Repair duplicate ids / empty key refs from corrupt JSON:
        // two channels sharing an id or keychain account would
        // overwrite each other's key.
        var seenChannelIDs = Set<UUID>()
        for i in loadedChannels.indices {
            if seenChannelIDs.contains(loadedChannels[i].id) {
                loadedChannels[i].id = UUID()
            }
            seenChannelIDs.insert(loadedChannels[i].id)
            if loadedChannels[i].apiKeyRef.isEmpty {
                loadedChannels[i].apiKeyRef =
                    "channel-\(loadedChannels[i].id.uuidString)"
            }
        }
        channels = loadedChannels
        let savedActive = d.string(forKey: "activeChannelID")
            .flatMap { UUID(uuidString: $0) }
        let active = loadedChannels.first(where: {
                $0.id == savedActive && $0.enabled
            })
            ?? loadedChannels.first(where: { $0.enabled })
            ?? loadedChannels.first(where: { $0.id == savedActive })
            ?? loadedChannels[0]
        activeChannelID = active.id
        baseURL = active.baseURL
        textModel = active.textModel
        imageModel = active.imageModel
        videoModel = active.videoModel
        audioModel = active.audioModel
        let storedKey = Keychain.load(account: active.apiKeyRef)
        apiKey = storedKey
        persistChannels()
        // Phase 6: custom skills / workflows / enable+active state.
        if let data = d.data(forKey: "customSkillsJSON"),
           let decoded = try? JSONDecoder().decode(
               [SkillDef].self, from: data) {
            customSkills = decoded.filter { !$0.id.isEmpty }
        }
        if let data = d.data(forKey: "customWorkflowsJSON"),
           let decoded = try? JSONDecoder().decode(
               [WorkflowTemplate].self, from: data) {
            customWorkflows = decoded.filter { !$0.id.isEmpty }
        }
        if let saved = d.array(forKey: "enabledSkillIDs") as? [String] {
            enabledSkillIDs = Set(saved)
        } else {
            // First Phase-6 launch: every builtin skill enabled.
            enabledSkillIDs = Set(SkillCatalog.builtin.map { $0.id })
        }
        // Phase 7: backend service + sync bookkeeping + MCP servers.
        // 2.0.1 migration: installs that never had a backend URL
        // get the default once. After that, clearing the field is
        // a deliberate "no backend" and must stick across launches.
        let savedBackendURL = d.string(forKey: "backendURL") ?? ""
        if savedBackendURL.isEmpty
            && !d.bool(forKey: "backendDefaultMigrated") {
            backendURL = "https://beeftv.7myz.cn"
            d.set(backendURL, forKey: "backendURL")
        } else {
            backendURL = savedBackendURL
        }
        d.set(true, forKey: "backendDefaultMigrated")
        backendToken = Keychain.load(account: "backend-token")
        if let saved = d.dictionary(forKey: "syncRevisions")
            as? [String: Int] {
            syncRevisions = saved
        }
        if let saved = d.dictionary(forKey: "syncStamps")
            as? [String: Double] {
            syncStamps = saved
        }
        if let data = d.data(forKey: "mcpServersJSON"),
           let decoded = try? JSONDecoder().decode(
               [MCPServerConfig].self, from: data) {
            mcpServers = decoded
        }
        let savedSkill = d.string(forKey: "activeSkillID")
        let knownIDs = Set(SkillCatalog.builtin.map { $0.id })
            .union(customSkills.map { $0.id })
        activeSkillID = savedSkill.flatMap {
            knownIDs.contains($0) ? $0 : nil
        }
        composerAspect = ParamCompat.sanitizeAspect(
            d.string(forKey: "composerAspect") ?? "9:16")
        load()
        // Nodes killed mid-generation with a persisted task id
        // resume polling instead of staying failed-interrupted.
        resumeInterruptedGenerations()
    }

    var currentProject: Project? {
        get { projects.first(where: { $0.id == currentProjectID }) ?? projects.first }
    }
    var currentIndex: Int? {
        if let id = currentProjectID, let i = projects.firstIndex(where: { $0.id == id }) { return i }
        return projects.isEmpty ? nil : 0
    }

    // MARK: Persistence (JSON in Documents, corrupt cache fails soft)
    private var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("projects.json")
    }
    var refsDir: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("refs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func load() {
        let fm = FileManager.default
        if let data = try? Data(contentsOf: fileURL), !data.isEmpty {
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
            var decoded = try? dec.decode([Project].self, from: data)
            if decoded == nil {
                // Salvage per project: one corrupt element must not
                // nuke the whole library.
                if let array = (try? JSONSerialization.jsonObject(
                    with: data)) as? [Any] {
                    var salvaged: [Project] = []
                    for element in array {
                        guard let elementData = try? JSONSerialization
                            .data(withJSONObject: element),
                              let project = try? dec.decode(
                                  Project.self, from: elementData)
                        else { continue }
                        salvaged.append(project)
                    }
                    if !salvaged.isEmpty { decoded = salvaged }
                }
            }
            if let decoded {
                // An empty array is a legitimate state (user deleted
                // every project) — never resurrect the sample.
                var seenIDs = Set<UUID>()
                projects = decoded.map { project in
                    var p = project.sanitizedForPersistence()
                    if seenIDs.contains(p.id) { p.id = UUID() }
                    seenIDs.insert(p.id)
                    for ni in p.nodes.indices
                    where p.nodes[ni].status == .running
                        || p.nodes[ni].status == .queued {
                        if p.nodes[ni].canResumeGeneration {
                            // Keep queued/running: init resumes
                            // polling genTaskID (404 -> uncertain,
                            // never a silent resubmit).
                            p.nodes[ni].errorMessage = nil
                        } else {
                            p.nodes[ni].status = .failed
                            p.nodes[ni].errorMessage = "上次生成被中断，可重试"
                        }
                    }
                    let resumableIDs = Set(p.nodes
                        .filter { $0.canResumeGeneration }
                        .map { $0.id })
                    for ni in p.nodes.indices {
                        let n = p.nodes[ni]
                        if abs(n.x) > 100000 || abs(n.y) > 100000 {
                            p.nodes[ni].x = 40 + Double(ni % 2) * 260
                            p.nodes[ni].y = 60 + Double(ni / 2) * 300
                        }
                        if !p.nodes[ni].shots.isEmpty {
                            p.nodes[ni].shots = ShotOps.renumber(
                                p.nodes[ni].shots.map { shot in
                                    var m = shot
                                    if m.status == "running"
                                        || m.status == "queued" {
                                        let linked = [m.imageNodeID,
                                                      m.videoNodeID]
                                            .compactMap { $0 }
                                        if !linked.contains(where: {
                                            resumableIDs.contains($0)
                                        }) {
                                            m.status = "failed"
                                        }
                                    }
                                    return m
                                })
                        }
                    }
                    return p
                }
                let savedCurrent = UserDefaults.standard
                    .string(forKey: "currentProjectID")
                    .flatMap { UUID(uuidString: $0) }
                currentProjectID = projects.first(
                    where: { $0.id == savedCurrent })?.id
                    ?? projects.first?.id
                return
            }
            // Corrupt cache: keep a copy for inspection, never
            // crash-loop on it.
            let backup = fileURL.deletingLastPathComponent()
                .appendingPathComponent(
                    "projects-corrupt-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6)).json")
            try? fm.copyItem(at: fileURL, to: backup)
        }
        projects = [Self.sampleProject()]
        currentProjectID = projects.first?.id
        saveNow()
    }

    func save() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            if Task.isCancelled { return }
            self?.saveNow()
        }
    }

    /// Write immediately (app backgrounding / termination): the
    /// 400ms debounce must not be the difference between keeping
    /// and losing the last edit when the user swipes the app away.
    func flushSave() {
        saveTask?.cancel()
        saveTask = nil
        saveNow()
    }

    @discardableResult
    private func saveNow() -> Bool {
        // Sanitize in memory too, so disk and UI never diverge and
        // a non-finite double can never fail the whole encode.
        let cleaned = projects.map { $0.sanitizedForPersistence() }
        if cleaned != projects { projects = cleaned }
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        do {
            let data = try enc.encode(projects)
            try data.write(to: fileURL, options: [.atomic])
            lastSaveError = nil
            return true
        } catch {
            lastSaveError = "项目保存失败：\(error.localizedDescription)"
            return false
        }
    }

    static func sampleProject() -> Project {
        let story = CanvasNode(kind: .text, title: "故事梗概",
            prompt: "末日废墟里，少年找到最后一瓶水，决定分给陌生人。",
            x: 40, y: 60)
        let img = CanvasNode(kind: .image, title: "镜头1 首帧",
            prompt: "末日废墟街道，少年蹲在开裂的柏油路上，手里握着一瓶矿泉水，夕阳逆光，电影感，竖版构图",
            x: 300, y: 60)
        let vid = CanvasNode(kind: .video, title: "镜头1 视频",
            prompt: "镜头缓慢推近，少年抬头看向远处走来的陌生人，风吹动灰尘，带环境声",
            x: 560, y: 60, duration: 6)
        return Project(name: "示例 · 最后一瓶水",
                       nodes: [story, img, vid],
                       connections: [Connection(from: story.id, to: img.id),
                                     Connection(from: img.id, to: vid.id)])
    }

    // MARK: Project CRUD
    @discardableResult
    func addProject(name: String, aspect: String? = nil) -> Project {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let ratio = ParamCompat.sanitizeAspect(aspect ?? composerAspect)
        var timeline = TimelineDoc.default
        timeline.aspectRatio = ratio
        let p = Project(name: trimmed.isEmpty ? "未命名项目" : trimmed,
                        timeline: timeline, aspectRatio: ratio)
        projects.insert(p, at: 0)
        currentProjectID = p.id
        save()
        return p
    }
    func project(id: UUID) -> Project? { projects.first(where: { $0.id == id }) }
    func renameProject(id: UUID, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let i = projects.firstIndex(where: { $0.id == id }),
              projects[i].name != trimmed else { return }
        projects[i].name = trimmed; projects[i].updatedAt = Date(); save()
    }
    func duplicateProject(id: UUID) {
        guard let src = projects.first(where: { $0.id == id }) else { return }
        var copy = src
        copy.id = UUID(); copy.name = src.name + " 副本"
        copy.createdAt = Date(); copy.updatedAt = Date()
        var idMap: [UUID: UUID] = [:]
        for n in src.nodes { idMap[n.id] = UUID() }
        var subjectMap: [UUID: UUID] = [:]
        copy.subjects = src.subjects.map { card in
            var m = card; m.id = UUID(); subjectMap[card.id] = m.id
            return m
        }
        copy.nodes = src.nodes.map { n in
            var m = n; m.id = idMap[n.id] ?? UUID()
            if m.status == .running || m.status == .queued { m.status = .idle }
            m.groupID = n.groupID.flatMap { idMap[$0] }
            m.subjectID = n.subjectID.flatMap { subjectMap[$0] }
            m.shots = n.shots.map { shot in
                var sh = shot
                sh.id = UUID()
                sh.imageNodeID = shot.imageNodeID.flatMap { idMap[$0] }
                sh.videoNodeID = shot.videoNodeID.flatMap { idMap[$0] }
                if sh.status == "running" || sh.status == "queued" { sh.status = "idle" }
                return sh
            }
            return m
        }
        copy.connections = src.connections.compactMap { c in
            guard let f = idMap[c.from], let t = idMap[c.to] else { return nil }
            return Connection(from: f, to: t)
        }
        // Timeline: fresh track/clip ids, nodeIDs remapped to the copy.
        copy.timeline.tracks = src.timeline.tracks.map { track in
            var t = track
            t.id = UUID()
            t.clips = track.clips.map { clip in
                var c = clip
                c.id = UUID()
                c.trackID = t.id
                c.nodeID = clip.nodeID.flatMap { idMap[$0] }
                return c
            }
            return t
        }
        projects.insert(copy, at: 0); save()
    }
    func deleteProject(id: UUID) {
        guard projects.contains(where: { $0.id == id }) else { return }
        projects.removeAll(where: { $0.id == id })
        if currentProjectID == id { currentProjectID = projects.first?.id }
        if pendingOpenProjectID == id { pendingOpenProjectID = nil }
        syncRevisions.removeValue(forKey: id.uuidString)
        syncStamps.removeValue(forKey: id.uuidString)
        if exportProjectID == id {
            if exportState.isRunning { cancelExport() }
            exportState = .idle
            exportProjectID = nil
        }
        save()
    }

    // MARK: Node / connection mutation on current project
    /// No-op mutations must not bump updatedAt (sync would call the
    /// project dirty and the project list would lie about recency).
    func mutateProject(id: UUID, _ body: (inout Project) -> Void) {
        guard let i = projects.firstIndex(where: { $0.id == id }) else { return }
        let before = projects[i]
        body(&projects[i])
        guard projects[i] != before else { return }
        projects[i].updatedAt = Date()
        save()
    }
    func mutateCurrent(_ body: (inout Project) -> Void) {
        guard let i = currentIndex else { return }
        let before = projects[i]
        body(&projects[i])
        guard projects[i] != before else { return }
        projects[i].updatedAt = Date()
        save()
    }
    func updateNode(projectID: UUID, nodeID: UUID, _ body: (inout CanvasNode) -> Void) {
        guard let pi = projects.firstIndex(where: { $0.id == projectID }),
              let ni = projects[pi].nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        let before = projects[pi].nodes[ni]
        body(&projects[pi].nodes[ni])
        guard projects[pi].nodes[ni] != before else { return }
        projects[pi].updatedAt = Date()
        save()
    }
    func node(projectID: UUID, nodeID: UUID) -> CanvasNode? {
        projects.first(where: { $0.id == projectID })?.nodes.first(where: { $0.id == nodeID })
    }
    // MARK: Subject library CRUD
    func subject(projectID: UUID, subjectID: UUID) -> SubjectCard? {
        projects.first(where: { $0.id == projectID })?.subjects
            .first(where: { $0.id == subjectID })
    }
    @discardableResult
    func addSubject(projectID: UUID, card: SubjectCard) -> SubjectCard {
        var card = card
        if project(id: projectID)?.subjects
            .contains(where: { $0.id == card.id }) == true {
            card.id = UUID()
        }
        let toAdd = card
        mutateProject(id: projectID) { $0.subjects.append(toAdd) }
        return toAdd
    }
    func updateSubject(projectID: UUID, subjectID: UUID,
                       _ body: (inout SubjectCard) -> Void) {
        guard let pi = projects.firstIndex(where: { $0.id == projectID }),
              let si = projects[pi].subjects.firstIndex(where: { $0.id == subjectID })
        else { return }
        let before = projects[pi].subjects[si]
        body(&projects[pi].subjects[si])
        // 定稿锁定 is enforced here, not only in the editor UI, so
        // the agent path cannot mutate a locked card either. The
        // one allowed transition is unlocking itself (locked
        // true -> false with every other field untouched); a body
        // that unlocks AND edits in one call is rejected whole.
        if before.locked {
            var unlockedOnly = before
            unlockedOnly.locked = false
            guard projects[pi].subjects[si] == before
                    || projects[pi].subjects[si] == unlockedOnly
            else {
                projects[pi].subjects[si] = before
                return
            }
        }
        guard projects[pi].subjects[si] != before else { return }
        projects[pi].updatedAt = Date()
        save()
    }
    func deleteSubject(projectID: UUID, subjectID: UUID) {
        // Locked定稿 cards cannot be deleted (unlock first).
        guard subject(projectID: projectID,
                      subjectID: subjectID)?.locked != true
        else { return }
        mutateProject(id: projectID) { p in
            p.subjects.removeAll(where: { $0.id == subjectID })
            for ni in p.nodes.indices where p.nodes[ni].subjectID == subjectID {
                p.nodes[ni].subjectID = nil
            }
        }
    }

    /// Delete nodes + their connections; deleting a group keeps its
    /// members (groupID cleared), deleting a shot-linked node clears
    /// the shot link so the storyboard never points at a ghost.
    func deleteNodes(projectID: UUID, ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        mutateProject(id: projectID) { p in
            p.nodes.removeAll(where: { ids.contains($0.id) })
            p.connections.removeAll(where: {
                ids.contains($0.from) || ids.contains($0.to)
            })
            for ni in p.nodes.indices {
                if let gid = p.nodes[ni].groupID, ids.contains(gid) {
                    p.nodes[ni].groupID = nil
                }
                for si in p.nodes[ni].shots.indices {
                    if let img = p.nodes[ni].shots[si].imageNodeID,
                       ids.contains(img) {
                        p.nodes[ni].shots[si].imageNodeID = nil
                        p.nodes[ni].shots[si].status = "idle"
                    }
                    if let vid = p.nodes[ni].shots[si].videoNodeID,
                       ids.contains(vid) {
                        p.nodes[ni].shots[si].videoNodeID = nil
                        p.nodes[ni].shots[si].status = "idle"
                    }
                }
            }
            // Timeline clips keep their source snapshot; only the
            // node link is cleared so nothing points at a ghost.
            for ti in p.timeline.tracks.indices {
                for ci in p.timeline.tracks[ti].clips.indices {
                    if let nid = p.timeline.tracks[ti].clips[ci].nodeID,
                       ids.contains(nid) {
                        p.timeline.tracks[ti].clips[ci].nodeID = nil
                    }
                }
            }
        }
    }

    // MARK: Timeline mutation

    /// Apply a pure TimelineOps transform and persist.
    func mutateTimeline(projectID: UUID,
                        _ body: (TimelineDoc) -> TimelineDoc) {
        mutateProject(id: projectID) { p in
            p.timeline = TimelineOps.sanitized(body(p.timeline))
        }
    }

    /// 加入时间线: video/image -> 主视频轨尾，audio -> 配音轨尾，
    /// storyboard -> 逐镜展开 + 台词字幕 + 匹配配音。
    /// Returns false for kinds that cannot be placed (subject/group).
    @discardableResult
    func addNodeToTimeline(projectID: UUID, nodeID: UUID) -> Bool {
        guard let p = project(id: projectID),
              let node = p.nodes.first(where: { $0.id == nodeID })
        else { return false }
        let before = p.timeline.clipCount
        mutateProject(id: projectID) { proj in
            proj.timeline = TimelineOps.sanitized(
                TimelineFactory.appending(node: node, project: proj,
                                          to: proj.timeline))
        }
        return (project(id: projectID)?.timeline.clipCount ?? before) > before
    }

    /// 一键粗剪: replace the timeline from storyboard / video nodes.
    func roughCutTimeline(projectID: UUID) {
        guard let p = project(id: projectID) else { return }
        let doc = TimelineFactory.roughCut(project: p)
        mutateProject(id: projectID) { $0.timeline = doc }
    }

    /// 从台词生成字幕 (dialogue timing; whisper transcription is Phase 7).
    func subtitlesFromDialogue(projectID: UUID) {
        guard let p = project(id: projectID) else { return }
        let doc = TimelineFactory.subtitlesFromDialogue(
            project: p, doc: p.timeline)
        mutateProject(id: projectID) { $0.timeline = doc }
    }

    /// Reference image coming from a connected upstream image node:
    /// its remote result URL, or — when the result only exists as a
    /// local file (media-tool output / downloaded result) — that
    /// file as a data URL, the same shape extra subject references
    /// already ride in. Oversized local files are not inlined.
    func upstreamImageURL(projectID: UUID, nodeID: UUID) -> String? {
        guard let p = projects.first(where: { $0.id == projectID }) else { return nil }
        for c in p.connections where c.to == nodeID {
            guard let n = p.nodes.first(where: { $0.id == c.from }),
                  n.kind == .image else { continue }
            if let url = n.resultURL, !url.isEmpty { return url }
            if let file = n.localResultFile,
               let data = attachmentData(file),
               data.count <= 12 * 1024 * 1024 {
                return ImageMime.dataURL(data)
            }
        }
        return nil
    }

    // MARK: Channels (Phase 4)

    var activeChannel: ModelChannel? {
        // A disabled channel must never be used just because it is
        // first / still the saved active id (settings repair picks
        // an enabled active at load; this guards runtime toggles).
        channels.first(where: { $0.id == activeChannelID && $0.enabled })
            ?? channels.first(where: { $0.enabled })
            ?? channels.first(where: { $0.id == activeChannelID })
    }

    private func persistChannels() {
        let d = UserDefaults.standard
        if let data = try? JSONEncoder().encode(channels) {
            d.set(data, forKey: "channelsJSON")
        }
        if let activeChannelID {
            d.set(activeChannelID.uuidString, forKey: "activeChannelID")
        }
    }

    private func syncActiveChannel(_ mutate: (inout ModelChannel) -> Void) {
        guard !applyingChannel, let id = activeChannelID,
              let i = channels.firstIndex(where: { $0.id == id })
        else { return }
        mutate(&channels[i])
        persistChannels()
    }

    /// Load a channel into the mirror (baseURL/models/apiKey). The
    /// applyingChannel flag keeps didSet from writing the incoming
    /// values into the outgoing channel or clobbering stored keys.
    func switchChannel(id: UUID) {
        guard let channel = channels.first(where: { $0.id == id })
        else { return }
        applyingChannel = true
        activeChannelID = channel.id
        baseURL = channel.baseURL
        textModel = channel.textModel
        imageModel = channel.imageModel
        videoModel = channel.videoModel
        audioModel = channel.audioModel
        apiKey = Keychain.load(account: channel.apiKeyRef)
        applyingChannel = false
        persistChannels()
    }

    @discardableResult
    func addChannel(_ channel: ModelChannel, apiKey newKey: String = "",
                    activate: Bool = false) -> ModelChannel {
        channels.append(channel)
        if !newKey.isEmpty {
            Keychain.save(newKey, account: channel.apiKeyRef)
        }
        persistChannels()
        if activate { switchChannel(id: channel.id) }
        return channel
    }

    /// Save an edited channel. apiKey nil = keep stored key; "" clears.
    func updateChannel(_ channel: ModelChannel, apiKey newKey: String?) {
        guard let i = channels.firstIndex(where: { $0.id == channel.id })
        else { return }
        channels[i] = channel
        if let newKey {
            Keychain.save(newKey, account: channel.apiKeyRef)
        }
        persistChannels()
        if channel.id == activeChannelID {
            if !channel.enabled,
               let next = channels.first(where: {
                   $0.enabled && $0.id != channel.id
               }) {
                switchChannel(id: next.id)
            } else {
                switchChannel(id: channel.id)
            }
        }
    }

    /// Delete a channel and its stored key. The last channel cannot be
    /// deleted (the app always needs an active channel).
    @discardableResult
    func deleteChannel(id: UUID) -> Bool {
        guard channels.count > 1,
              let channel = channels.first(where: { $0.id == id })
        else { return false }
        channels.removeAll(where: { $0.id == id })
        if !channels.contains(where: { $0.apiKeyRef == channel.apiKeyRef }) {
            Keychain.delete(account: channel.apiKeyRef)
        }
        if activeChannelID == id, let next = channels.first {
            switchChannel(id: next.id)
        } else {
            persistChannels()
        }
        return true
    }

    func storedKey(for channel: ModelChannel) -> String {
        Keychain.load(account: channel.apiKeyRef)
    }

    /// Client for any channel (test connection / fetch models before
    /// switching). apiKeyOverride lets the editor test unsaved input.
    func api(for channel: ModelChannel,
             apiKeyOverride: String? = nil) -> APIClient {
        APIClient(baseURL: channel.baseURL,
                  apiKey: apiKeyOverride ?? storedKey(for: channel),
                  protocolKind: channel.protocolKind)
    }

    /// Fetch a channel's model list (also the connection test).
    func fetchModels(channel: ModelChannel,
                     apiKeyOverride: String? = nil) async throws -> [String] {
        try await api(for: channel, apiKeyOverride: apiKeyOverride).models()
    }

    var api: APIClient {
        APIClient(baseURL: baseURL, apiKey: apiKey,
                  protocolKind: activeChannel?.protocolKind ?? "openai")
    }
}

extension AppStore {
    /// Persist one composer attachment image into Documents/refs.
    /// Returns the filename, or nil when the write failed.
    func saveAttachment(_ data: Data) -> String? {
        let name = "attach-\(UUID().uuidString.prefix(8)).jpg"
        do {
            try data.write(to: refsDir.appendingPathComponent(name),
                           options: [.atomic])
            return name
        } catch { return nil }
    }

    func attachmentData(_ file: String) -> Data? {
        // Basename only: a stored "../projects.json" must never
        // escape the refs directory.
        let base = (file as NSString).lastPathComponent
        guard !base.isEmpty, base != ".", base != ".." else { return nil }
        return try? Data(contentsOf: refsDir.appendingPathComponent(base))
    }

    /// Apply composer 画幅 + reference images to a built project
    /// (2.0.2): project/timeline/node aspect set to the chosen ratio;
    /// reference images become a 「参考主体」 subject card (+ canvas
    /// subject node) and every image/video node gets the first image
    /// as referenceFile plus an @参考主体 prompt ref, so generation
    /// requests carry them. Idempotent — safe after tool builds that
    /// already attached them.
    func applyComposerContext(projectID: UUID, ratio: String,
                              referenceFiles: [String]) {
        let ratio = ParamCompat.sanitizeAspect(ratio)
        mutateProject(id: projectID) { proj in
            proj.aspectRatio = ratio
            proj.timeline.aspectRatio = ratio
            var subjectID: UUID? = nil
            if !referenceFiles.isEmpty {
                if let i = proj.subjects.firstIndex(
                    where: { $0.name == "参考主体" }) {
                    for f in referenceFiles
                    where !proj.subjects[i].refFiles.contains(f)
                        && proj.subjects[i].refFiles.count
                            < SubjectCard.maxRefFiles {
                        proj.subjects[i].refFiles.append(f)
                    }
                    subjectID = proj.subjects[i].id
                } else {
                    let card = SubjectCard(
                        name: "参考主体", kind: "道具",
                        desc: "用户在助手对话中添加的参考图（产品/人物/场景），生成时外观、颜色与构图保持一致",
                        refFiles: Array(referenceFiles
                            .prefix(SubjectCard.maxRefFiles)))
                    proj.subjects.append(card)
                    subjectID = card.id
                }
                if let subjectID,
                   !proj.nodes.contains(where: {
                       $0.kind == .subject && $0.subjectID == subjectID
                   }) {
                    proj.nodes.append(CanvasNode(
                        kind: .subject, title: "参考主体",
                        prompt: "助手对话添加的参考图",
                        x: 40, y: -260, aspectRatio: ratio,
                        subjectID: subjectID))
                }
            }
            for i in proj.nodes.indices
            where proj.nodes[i].kind == .image
                || proj.nodes[i].kind == .video {
                proj.nodes[i].aspectRatio = ratio
                if let first = referenceFiles.first {
                    if proj.nodes[i].referenceFile == nil {
                        proj.nodes[i].referenceFile = first
                    }
                    if !proj.nodes[i].prompt.contains("@参考主体") {
                        proj.nodes[i].prompt += " @参考主体"
                    }
                }
            }
        }
        save()
    }
}
