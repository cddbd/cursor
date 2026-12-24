import Foundation

/// Phase 5 AppStore glue for import/export (file IO + share sheet).
/// Pure package logic is in ProjectPackage.swift / MediaMath.swift.

extension AppStore {
    private func exportDirectory() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("beeftv-export", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// format: zip （工程包，含素材） / json (.beeftv.json) /
    /// desktop （桌面画布 JSON). Returns a shareable file URL.
    func exportProjectToFile(projectID: UUID,
                             format: String) throws -> URL {
        guard let project = project(id: projectID) else {
            throw PackageError(message: "项目不存在")
        }
        let base = ProjectPackage.safeFilename(project.name)
        let data: Data
        let filename: String
        switch format {
        case "json":
            data = try ProjectPackage.exportJSON(project: project)
            filename = "\(base).\(ProjectPackage.jsonExtension)"
        case "desktop":
            data = try ProjectPackage.exportDesktopJSON(project: project)
            filename = "\(base)-桌面画布.json"
        case "zip":
            data = try ProjectPackage.exportZip(project: project,
                                                refsDir: refsDir)
            filename = "\(base).zip"
        default:
            throw PackageError(message: "不支持的导出格式：\(format)")
        }
        // Never overwrite a file a share sheet may still be reading.
        var url = exportDirectory().appendingPathComponent(filename)
        if FileManager.default.fileExists(atPath: url.path) {
            let stem = (filename as NSString).deletingPathExtension
            let ext = (filename as NSString).pathExtension
            var n = 2
            while FileManager.default.fileExists(atPath: url.path) {
                url = exportDirectory().appendingPathComponent(
                    ext.isEmpty ? "\(stem)-\(n)" : "\(stem)-\(n).\(ext)")
                n += 1
            }
        }
        try data.write(to: url, options: [.atomic])
        return url
    }

    /// Export a group node (with members) or an ad-hoc selection as
    /// .beeftv-group.json. Selection exports get a synthetic frame.
    func exportGroupToFile(projectID: UUID, groupID: UUID? = nil,
                           selectedIDs: Set<UUID> = []) throws -> URL {
        guard let project = project(id: projectID) else {
            throw PackageError(message: "项目不存在")
        }
        let group: CanvasNode
        let members: [CanvasNode]
        if let groupID,
           let found = project.nodes.first(where: { $0.id == groupID }),
           found.kind == .group {
            group = found
            members = project.nodes.filter { $0.groupID == groupID }
        } else {
            members = project.nodes.filter {
                selectedIDs.contains($0.id) && $0.kind != .group
            }
            guard !members.isEmpty else {
                throw PackageError(message: "先选中要导出的节点或分组")
            }
            let minX = members.map { $0.x }.min() ?? 0
            let minY = members.map { $0.y }.min() ?? 0
            let maxX = (members.map { $0.x }.max() ?? 0) + 210
            let maxY = (members.map { $0.y }.max() ?? 0) + 250
            group = CanvasNode(
                kind: .group, title: "\(project.name) 分组",
                x: minX - 24, y: minY - 64,
                groupW: max(300, maxX - minX + 48),
                groupH: max(220, maxY - minY + 88))
        }
        guard !members.isEmpty else {
            throw PackageError(message: "这个分组还没有成员节点")
        }
        let data = try ProjectPackage.exportGroupJSON(
            title: group.title, group: group, members: members,
            connections: project.connections,
            subjects: project.subjects)
        let filename = "\(ProjectPackage.safeFilename(group.title))"
            + ".\(ProjectPackage.groupExtension)"
        let url = exportDirectory().appendingPathComponent(filename)
        try data.write(to: url, options: [.atomic])
        return url
    }

    /// Agent export_project: build the zip package and surface the
    /// system share sheet (RootView observes pendingShareURL).
    @discardableResult
    func prepareProjectExportShare(projectID: UUID) -> String? {
        do {
            let url = try exportProjectToFile(projectID: projectID,
                                              format: "zip")
            pendingShareURL = url
            return url.lastPathComponent
        } catch {
            return nil
        }
    }

    /// Import a picked file as a new project and switch to it.
    @discardableResult
    func importProjectFile(url: URL) throws
        -> ProjectPackage.ImportResult {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if let size = (try? FileManager.default
            .attributesOfItem(atPath: url.path))?[.size] as? NSNumber,
           size.intValue > 512 * 1024 * 1024 {
            throw PackageError(message: "文件超过 512MB，导入不了")
        }
        let data = try Data(contentsOf: url)
        let result = try ProjectPackage.importProject(
            data: data, refsDir: refsDir)
        projects.insert(result.project, at: 0)
        currentProjectID = result.project.id
        save()
        requestCanvasFocus(ids: result.project.nodes.map { $0.id })
        return result
    }

    /// Import a .beeftv-group.json into an existing canvas, offset
    /// below existing work so it never lands on top of it.
    @discardableResult
    func importGroupFile(url: URL, into projectID: UUID) throws -> Int {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let canvas = try ProjectPackage.importGroup(data: data)
        guard let project = project(id: projectID) else {
            throw PackageError(message: "项目不存在")
        }
        let offsetY = (project.nodes.map { $0.y }.max() ?? 0) + 340
        let offsetX = project.nodes.map { $0.x }.min() ?? 40
        var nodes = canvas.nodes
        for i in nodes.indices {
            nodes[i].x += offsetX
            nodes[i].y += offsetY
        }
        mutateProject(id: projectID) { proj in
            proj.subjects.append(contentsOf: canvas.subjects)
            proj.nodes.append(contentsOf: nodes)
            proj.connections.append(contentsOf: canvas.connections)
        }
        requestCanvasFocus(ids: nodes.map { $0.id })
        return nodes.count
    }
}
