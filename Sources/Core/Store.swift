import Foundation
import SwiftUI
import Security

// MARK: - Keychain (API key lives here only)
enum Keychain {
    private static let service = "cn.7myz.beeftv"
    private static let account = "api-key"
    static func save(_ value: String) {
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
    static func load() -> String {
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
}

// MARK: - Crash self-report
enum CrashReporter {
    static var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("last-crash.txt")
    }
    static func install() {
        NSSetUncaughtExceptionHandler { ex in
            let text = "\(Date())\n\(ex.name.rawValue)\n\(ex.reason ?? "")\n" +
                ex.callStackSymbols.joined(separator: "\n")
            try? text.write(to: CrashReporter.fileURL, atomically: true, encoding: .utf8)
        }
    }
    static var lastCrash: String? {
        try? String(contentsOf: fileURL, encoding: .utf8)
    }
    static func clear() { try? FileManager.default.removeItem(at: fileURL) }
}

// MARK: - App store
@MainActor
final class AppStore: ObservableObject {
    @Published var projects: [Project] = []
    @Published var currentProjectID: UUID?
    @Published var baseURL: String {
        didSet { UserDefaults.standard.set(baseURL, forKey: "baseURL") }
    }
    @Published var textModel: String { didSet { UserDefaults.standard.set(textModel, forKey: "textModel") } }
    @Published var imageModel: String { didSet { UserDefaults.standard.set(imageModel, forKey: "imageModel") } }
    @Published var videoModel: String { didSet { UserDefaults.standard.set(videoModel, forKey: "videoModel") } }
    @Published var apiKey: String { didSet { Keychain.save(apiKey) } }
    @Published var generatingNodeIDs: Set<UUID> = []
    /// 助手建完分镜后请求画布把镜头对准新节点（跨 Tab 共享状态）
    @Published var canvasFocusIDs: [UUID] = []
    @Published var canvasFocusToken = 0
    func requestCanvasFocus(ids: [UUID]) {
        canvasFocusIDs = ids
        canvasFocusToken += 1
    }

    private var saveTask: Task<Void, Never>?

    init() {
        let d = UserDefaults.standard
        baseURL = (d.string(forKey: "baseURL")?.isEmpty == false) ? d.string(forKey: "baseURL")! : "https://muse.7myz.cn/v1"
        textModel = d.string(forKey: "textModel") ?? "muse-spark"
        imageModel = d.string(forKey: "imageModel") ?? "muse-image-2.0"
        videoModel = d.string(forKey: "videoModel") ?? "muse-video-2.0"
        apiKey = Keychain.load()
        load()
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
        if let data = try? Data(contentsOf: fileURL) {
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
            if let decoded = try? dec.decode([Project].self, from: data), !decoded.isEmpty {
                projects = decoded
                // A node left mid-generation by a previous session is not still running.
                for pi in projects.indices {
                    for ni in projects[pi].nodes.indices
                    where projects[pi].nodes[ni].status == .running || projects[pi].nodes[ni].status == .queued {
                        projects[pi].nodes[ni].status = .failed
                        projects[pi].nodes[ni].errorMessage = "上次生成被中断，可重试"
                    }
                }
                // 坏坐标（NaN/无穷/天文数字）会让节点渲染到屏幕外，载入时修复
                for pi in projects.indices {
                    for ni in projects[pi].nodes.indices {
                        let n = projects[pi].nodes[ni]
                        if !n.x.isFinite || !n.y.isFinite || abs(n.x) > 100000 || abs(n.y) > 100000 {
                            projects[pi].nodes[ni].x = 40 + Double(ni % 2) * 260
                            projects[pi].nodes[ni].y = 60 + Double(ni / 2) * 300
                        }
                    }
                }
                currentProjectID = projects.first?.id
                return
            }
            // Corrupt cache: keep a copy for inspection, never crash-loop on it.
            let backup = fileURL.deletingLastPathComponent()
                .appendingPathComponent("projects-corrupt-\(Int(Date().timeIntervalSince1970)).json")
            try? fm.moveItem(at: fileURL, to: backup)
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
    private func saveNow() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        guard let data = try? enc.encode(projects) else { return }
        try? data.write(to: fileURL, options: [.atomic])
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
    func addProject(name: String) -> Project {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = Project(name: trimmed.isEmpty ? "未命名项目" : trimmed)
        projects.insert(p, at: 0)
        currentProjectID = p.id
        save()
        return p
    }
    func project(id: UUID) -> Project? { projects.first(where: { $0.id == id }) }
    func renameProject(id: UUID, name: String) {
        guard let i = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[i].name = name; projects[i].updatedAt = Date(); save()
    }
    func duplicateProject(id: UUID) {
        guard let src = projects.first(where: { $0.id == id }) else { return }
        var copy = src
        copy.id = UUID(); copy.name = src.name + " 副本"
        copy.createdAt = Date(); copy.updatedAt = Date()
        var idMap: [UUID: UUID] = [:]
        copy.nodes = src.nodes.map { n in
            var m = n; m.id = UUID(); idMap[n.id] = m.id
            if m.status == .running || m.status == .queued { m.status = .idle }
            return m
        }
        copy.connections = src.connections.compactMap { c in
            guard let f = idMap[c.from], let t = idMap[c.to] else { return nil }
            return Connection(from: f, to: t)
        }
        projects.insert(copy, at: 0); save()
    }
    func deleteProject(id: UUID) {
        projects.removeAll(where: { $0.id == id })
        if currentProjectID == id { currentProjectID = projects.first?.id }
        save()
    }

    // MARK: Node / connection mutation on current project
    func mutateProject(id: UUID, _ body: (inout Project) -> Void) {
        guard let i = projects.firstIndex(where: { $0.id == id }) else { return }
        body(&projects[i])
        projects[i].updatedAt = Date()
        save()
    }
    func mutateCurrent(_ body: (inout Project) -> Void) {
        guard let i = currentIndex else { return }
        body(&projects[i])
        projects[i].updatedAt = Date()
        save()
    }
    func updateNode(projectID: UUID, nodeID: UUID, _ body: (inout CanvasNode) -> Void) {
        guard let pi = projects.firstIndex(where: { $0.id == projectID }),
              let ni = projects[pi].nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        body(&projects[pi].nodes[ni])
        projects[pi].updatedAt = Date()
        save()
    }
    func node(projectID: UUID, nodeID: UUID) -> CanvasNode? {
        projects.first(where: { $0.id == projectID })?.nodes.first(where: { $0.id == nodeID })
    }
    /// Reference image URL coming from a connected upstream image node, if any.
    func upstreamImageURL(projectID: UUID, nodeID: UUID) -> String? {
        guard let p = projects.first(where: { $0.id == projectID }) else { return nil }
        for c in p.connections where c.to == nodeID {
            if let n = p.nodes.first(where: { $0.id == c.from }),
               n.kind == .image, let url = n.resultURL { return url }
        }
        return nil
    }

    var api: APIClient { APIClient(baseURL: baseURL, apiKey: apiKey) }
}
