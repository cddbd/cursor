import Foundation
#if canImport(Compression)
import Compression
#endif

/// Phase 5 import/export: our .beeftv.json project package, a
/// stored-method ZIP writer/reader (no third-party deps), desktop
/// .beeftv-group.json group files, and tolerant desktop canvas
/// import. Foundation (+ system Compression for deflate entries)
/// only, so CI self-tests exercise CRC/zip/package round-trips.
/// AppStore/UI glue lives in PackageIO.swift.

struct PackageError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

// MARK: - CRC32 (IEEE, zip flavour)

enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }
}

// MARK: - Minimal ZIP (stored write; stored + deflate read)

enum ZipArchive {
    struct Entry {
        var name: String
        var data: Data
    }

    private static func appendU16(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }
    private static func appendU32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    private static func dosDateTime(_ date: Date) -> (UInt16, UInt16) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let c = cal.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, min(2107, c.year ?? 1980))
        let dosDate = UInt16(((year - 1980) << 9)
            | ((c.month ?? 1) << 5) | (c.day ?? 1))
        let dosTime = UInt16(((c.hour ?? 0) << 11)
            | ((c.minute ?? 0) << 5) | ((c.second ?? 0) / 2))
        return (dosDate, dosTime)
    }

    /// Stored (uncompressed) zip. Media files barely compress, and
    /// stored entries keep the writer tiny and dependency-free.
    static func write(entries: [Entry], date: Date = Date()) -> Data {
        var out = Data()
        var central = Data()
        let (dosDate, dosTime) = dosDateTime(date)
        for entry in entries.prefix(60_000) {
            // Name length is UInt16 in the format; truncate on a
            // UTF-8 boundary instead of trapping on conversion.
            var name = entry.name
            while name.utf8.count > 512 { name.removeLast() }
            let nameBytes = Data(name.utf8)
            let crc = CRC32.checksum(entry.data)
            let size = UInt32(min(entry.data.count, Int(UInt32.max)))
            let localOffset = UInt32(out.count)
            // Local file header
            appendU32(0x04034B50, to: &out)
            appendU16(20, to: &out)          // version needed
            appendU16(0x0800, to: &out)      // UTF-8 filename flag
            appendU16(0, to: &out)           // method: stored
            appendU16(dosTime, to: &out)
            appendU16(dosDate, to: &out)
            appendU32(crc, to: &out)
            appendU32(size, to: &out)
            appendU32(size, to: &out)
            appendU16(UInt16(nameBytes.count), to: &out)
            appendU16(0, to: &out)           // extra length
            out.append(nameBytes)
            out.append(entry.data)
            // Central directory header
            appendU32(0x02014B50, to: &central)
            appendU16(20, to: &central)      // version made by
            appendU16(20, to: &central)      // version needed
            appendU16(0x0800, to: &central)
            appendU16(0, to: &central)
            appendU16(dosTime, to: &central)
            appendU16(dosDate, to: &central)
            appendU32(crc, to: &central)
            appendU32(size, to: &central)
            appendU32(size, to: &central)
            appendU16(UInt16(nameBytes.count), to: &central)
            appendU16(0, to: &central)       // extra
            appendU16(0, to: &central)       // comment
            appendU16(0, to: &central)       // disk number
            appendU16(0, to: &central)       // internal attrs
            appendU32(0, to: &central)       // external attrs
            appendU32(localOffset, to: &central)
            central.append(nameBytes)
        }
        let centralOffset = UInt32(out.count)
        out.append(central)
        // End of central directory
        appendU32(0x06054B50, to: &out)
        appendU16(0, to: &out)
        appendU16(0, to: &out)
        appendU16(UInt16(min(entries.count, Int(UInt16.max))), to: &out)
        appendU16(UInt16(min(entries.count, Int(UInt16.max))), to: &out)
        appendU32(UInt32(central.count), to: &out)
        appendU32(centralOffset, to: &out)
        appendU16(0, to: &out)               // comment length
        return out
    }

    static func isZip(_ data: Data) -> Bool {
        data.count >= 4 && data[0] == 0x50 && data[1] == 0x4B
            && data[2] == 0x03 && data[3] == 0x04
    }

    /// Read all entries (stored + deflate). Returns nil on anything
    /// malformed; caps entry count / sizes so a hostile file cannot
    /// exhaust memory.
    static func read(_ data: Data) -> [Entry]? {
        let bytes = [UInt8](data)
        func u16(_ off: Int) -> Int? {
            guard off >= 0, off + 2 <= bytes.count else { return nil }
            return Int(bytes[off]) | (Int(bytes[off + 1]) << 8)
        }
        func u32(_ off: Int) -> Int? {
            guard off >= 0, off + 4 <= bytes.count else { return nil }
            return Int(bytes[off]) | (Int(bytes[off + 1]) << 8)
                | (Int(bytes[off + 2]) << 16) | (Int(bytes[off + 3]) << 24)
        }
        func isEOCD(_ off: Int) -> Bool {
            off >= 0 && off + 4 <= bytes.count
                && bytes[off] == 0x50 && bytes[off + 1] == 0x4B
                && bytes[off + 2] == 0x05 && bytes[off + 3] == 0x06
        }
        func extract(localOffset: Int, method: Int,
                     compressedSize: Int,
                     uncompressedSize: Int) -> Data? {
            guard localOffset + 30 <= bytes.count,
                  bytes[localOffset] == 0x50,
                  bytes[localOffset + 1] == 0x4B,
                  bytes[localOffset + 2] == 0x03,
                  bytes[localOffset + 3] == 0x04,
                  let nameLen = u16(localOffset + 26),
                  let extraLen = u16(localOffset + 28)
            else { return nil }
            let start = localOffset + 30 + nameLen + extraLen
            guard start >= 0, compressedSize >= 0,
                  start + compressedSize <= bytes.count,
                  uncompressedSize <= 256 * 1024 * 1024
            else { return nil }
            let payload = Data(bytes[start..<(start + compressedSize)])
            switch method {
            case 0: return payload
            case 8: return inflate(payload, expectedSize: uncompressedSize)
            default: return nil
            }
        }

        guard bytes.count >= 22 else { return nil }
        var eocd: Int? = nil
        var i = bytes.count - 22
        let floor = max(0, bytes.count - 22 - 65536)
        while i >= floor {
            if isEOCD(i) { eocd = i; break }
            i -= 1
        }
        guard let eocd, let cdOffset = u32(eocd + 16),
              let count = u16(eocd + 10), count <= 2000
        else { return nil }
        var entries: [Entry] = []
        var totalUncompressed = 0
        var off = cdOffset
        for _ in 0..<count {
            guard off + 46 <= bytes.count,
                  bytes[off] == 0x50, bytes[off + 1] == 0x4B,
                  bytes[off + 2] == 0x01, bytes[off + 3] == 0x02,
                  let method = u16(off + 10),
                  let compSize = u32(off + 20),
                  let uncompSize = u32(off + 24),
                  let crc = u32(off + 16),
                  let nameLen = u16(off + 28),
                  let extraLen = u16(off + 30),
                  let commentLen = u16(off + 32),
                  let localOffset = u32(off + 42),
                  off + 46 + nameLen + extraLen + commentLen
                      <= bytes.count
            else { return nil }
            let name = String(
                bytes: bytes[(off + 46)..<(off + 46 + nameLen)],
                encoding: .utf8) ?? ""
            totalUncompressed += uncompSize
            guard totalUncompressed <= 512 * 1024 * 1024,
                  !entries.contains(where: { $0.name == name })
            else { return nil }
            if !name.hasSuffix("/") {
                guard let payload = extract(
                    localOffset: localOffset, method: method,
                    compressedSize: compSize,
                    uncompressedSize: uncompSize),
                      payload.count == uncompSize,
                      CRC32.checksum(payload) == UInt32(crc)
                else { return nil }
                entries.append(Entry(name: name, data: payload))
            }
            off += 46 + nameLen + extraLen + commentLen
        }
        return entries
    }

    private static func inflate(_ payload: Data,
                                expectedSize: Int) -> Data? {
        #if canImport(Compression)
        if payload.isEmpty {
            return expectedSize == 0 ? Data() : nil
        }
        var capacity = max(expectedSize, payload.count * 4, 65536)
        for _ in 0..<4 {
            var dst = [UInt8](repeating: 0, count: capacity)
            var src = [UInt8](payload)
            let written = compression_decode_buffer(
                &dst, capacity, &src, src.count, nil, COMPRESSION_ZLIB)
            if written > 0 {
                // Exact size only: a truncated/corrupt deflate
                // stream must fail, not return partial media.
                if written == expectedSize {
                    return Data(dst.prefix(written))
                }
                if written < capacity { return nil }
            }
            capacity *= 4
            if capacity > 256 * 1024 * 1024 { return nil }
        }
        return nil
        #else
        return nil
        #endif
    }
}

// MARK: - Our project package (.beeftv.json)

struct BeefPackageFile: Codable {
    var format: String = "beeftv-mobile-project"
    var version: Int = 1
    var exportedAt: Date = Date()
    var project: Project
}

enum ProjectPackage {
    static let jsonExtension = "beeftv.json"
    static let groupExtension = "beeftv-group.json"

    static func safeFilename(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|")
        var out = name.components(separatedBy: bad).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if out.isEmpty { out = "未命名项目" }
        return String(out.prefix(60))
    }

    /// Every refs-dir filename a project depends on.
    static func referencedFiles(_ project: Project) -> [String] {
        var files: [String] = []
        func add(_ file: String?) {
            guard let file, !file.isEmpty else { return }
            let base = (file as NSString).lastPathComponent
            guard !base.isEmpty, base != ".", base != "..",
                  !files.contains(base) else { return }
            files.append(base)
        }
        for node in project.nodes {
            add(node.referenceFile)
            add(node.lastFrameFile)
            add(node.audioFile)
            add(node.localResultFile)
        }
        for card in project.subjects {
            for file in card.refFiles { add(file) }
        }
        for track in project.timeline.tracks {
            for clip in track.clips { add(clip.sourceFile) }
        }
        return files
    }

    private static func jsonEncoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return enc
    }
    private static func jsonDecoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }

    static func exportJSON(project: Project) throws -> Data {
        do {
            return try jsonEncoder().encode(
                BeefPackageFile(project: project))
        } catch {
            throw PackageError(message: "导出失败：\(error.localizedDescription)")
        }
    }

    /// Zip package: manifest.json + project.json (our format) +
    /// projects.json (desktop envelope, best-effort) + assets/<file>
    /// for every referenced local file that exists.
    static func exportZip(project: Project, refsDir: URL) throws -> Data {
        var entries: [ZipArchive.Entry] = []
        var assetPaths: [String] = []
        var desktopFiles: [[String: Any]] = []
        for file in referencedFiles(project) {
            let url = refsDir.appendingPathComponent(file)
            guard let data = try? Data(contentsOf: url), !data.isEmpty
            else { continue }
            let path = "assets/\(file)"
            entries.append(ZipArchive.Entry(name: path, data: data))
            assetPaths.append(path)
            desktopFiles.append([
                "storageKey": file, "path": path,
                "mimeType": mimeType(for: file),
                "bytes": data.count,
            ])
        }
        let manifest = PackageManifest(
            exportedAt: Date(), projectName: project.name,
            nodeCount: project.nodes.count,
            subjectCount: project.subjects.count,
            assetFiles: assetPaths)
        if let manifestData = PackageManifest.encode(manifest) {
            entries.insert(ZipArchive.Entry(
                name: "manifest.json", data: manifestData), at: 0)
        }
        entries.insert(ZipArchive.Entry(
            name: "project.json",
            data: try exportJSON(project: project)),
            at: min(1, entries.count))
        if let desktopData = try? JSONSerialization.data(
            withJSONObject: withDesktopTimeline(
                DesktopMapping.desktopExportFileDict(
                    project: project, files: desktopFiles),
                project: project),
            options: [.prettyPrinted, .sortedKeys]) {
            entries.append(ZipArchive.Entry(
                name: "projects.json", data: desktopData))
        }
        return ZipArchive.write(entries: entries)
    }

    static func exportGroupJSON(title: String, group: CanvasNode,
                                members: [CanvasNode],
                                connections: [Connection],
                                subjects: [SubjectCard] = []) throws -> Data {
        let dict = DesktopMapping.groupTemplateDict(
            title: title, group: group, members: members,
            connections: connections, subjects: subjects)
        do {
            return try JSONSerialization.data(
                withJSONObject: dict,
                options: [.prettyPrinted, .sortedKeys])
        } catch {
            throw PackageError(message: "导出分组失败：\(error.localizedDescription)")
        }
    }

    static func exportDesktopJSON(project: Project) throws -> Data {
        do {
            return try JSONSerialization.data(
                withJSONObject: withDesktopTimeline(
                    DesktopMapping.desktopExportFileDict(
                        project: project),
                    project: project),
                options: [.prettyPrinted, .sortedKeys])
        } catch {
            throw PackageError(message: "导出失败：\(error.localizedDescription)")
        }
    }

    private static func mimeType(for file: String) -> String {
        switch (file as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "mp4", "mov": return "video/mp4"
        case "mp3": return "audio/mpeg"
        case "caf", "m4a": return "audio/mp4"
        case "wav": return "audio/wav"
        default: return "application/octet-stream"
        }
    }

    // MARK: Import

    struct ImportResult {
        var project: Project
        var kind: String        // 手机工程包 / 桌面工程 / 分组模板
        var restoredFiles: Int
        var warnings: [String] = []
    }

    /// Import a project from file data (our json/zip, desktop
    /// zip/json, group template). Asset files are restored into
    /// refsDir under fresh names; all IDs are remapped so importing
    /// never collides with existing work.
    static func importProject(data: Data, refsDir: URL) throws
        -> ImportResult {
        if ZipArchive.isZip(data) {
            return try importZip(data: data, refsDir: refsDir)
        }
        return try importJSON(data: data, refsDir: refsDir)
    }

    private static func importJSON(data: Data, refsDir: URL) throws
        -> ImportResult {
        let dec = jsonDecoder()
        if let dict = (try? JSONSerialization.jsonObject(with: data))
            as? [String: Any],
           dict["format"] as? String == "beeftv-mobile-project" {
            guard dict["project"] is [String: Any] else {
                throw PackageError(message: "工程包缺少 project 数据")
            }
            let version = (dict["version"] as? NSNumber)?.intValue ?? 1
            guard version <= 1 else {
                throw PackageError(
                    message: "工程包版本 v\(version) 太新，先升级 BeefTV")
            }
            if let package = try? dec.decode(
                BeefPackageFile.self, from: data) {
                return ImportResult(
                    project: remapIDs(package.project),
                    kind: "手机工程包", restoredFiles: 0)
            }
            throw PackageError(message: "工程包数据损坏，读不出来")
        }
        if let projects = try? dec.decode([Project].self, from: data),
           let first = projects.first {
            var warnings: [String] = []
            if projects.count > 1 {
                warnings.append(
                    "文件里有 \(projects.count) 个项目，只导入了第一个")
            }
            return ImportResult(project: remapIDs(first),
                                kind: "手机工程包", restoredFiles: 0,
                                warnings: warnings)
        }
        // Bare mobile Project only when it really looks like one:
        // our tolerant decoders would otherwise swallow desktop
        // canvas JSON (nodes with type/position/metadata) as a
        // garbage project before DesktopMapping ever sees it.
        if let dict = (try? JSONSerialization.jsonObject(with: data))
            as? [String: Any],
           dict["name"] is String,
           let firstNode = (dict["nodes"] as? [[String: Any]])?.first,
           firstNode["kind"] is String,
           let bare = try? dec.decode(Project.self, from: data),
           !bare.nodes.isEmpty {
            return ImportResult(project: remapIDs(bare),
                                kind: "手机工程包", restoredFiles: 0)
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data),
              let canvas = DesktopMapping.parseDesktopCanvas(obj)
        else {
            throw PackageError(
                message: "认不出这个文件：支持 .beeftv.json / 工程 .zip / "
                    + "桌面 .beeftv-group.json / 桌面画布 JSON")
        }
        let isGroup = (obj as? [String: Any])?["format"] as? String
            == "beeftv-group-template"
            || (obj as? [String: Any])?["group"] != nil
        var project = Project(
            name: canvas.title.isEmpty ? "导入的项目" : canvas.title,
            nodes: canvas.nodes, connections: canvas.connections,
            subjects: canvas.subjects)
        var warnings: [String] = []
        if let dict = obj as? [String: Any],
           let list = dict["projects"] as? [[String: Any]],
           list.count > 1 {
            warnings.append(
                "桌面包里有 \(list.count) 个画布，只导入了第一个")
        }
        if let timeline = parseDesktopTimeline(obj, canvas: canvas) {
            project.timeline = timeline.doc
            warnings.append(contentsOf: timeline.warnings)
        }
        project = remapIDs(project)
        return ImportResult(
            project: project,
            kind: isGroup ? "分组模板" : "桌面画布",
            restoredFiles: 0, warnings: warnings)
    }

    private static func importZip(data: Data, refsDir: URL) throws
        -> ImportResult {
        guard let entries = ZipArchive.read(data) else {
            throw PackageError(message: "这个 zip 读不出来，可能已损坏")
        }
        var byName = Dictionary(
            entries.map { ($0.name, $0.data) },
            uniquingKeysWith: { first, _ in first })
        // Tolerate a wrapping folder (Finder-made zips).
        for entry in entries {
            let base = (entry.name as NSString).lastPathComponent
            if (base == "project.json" || base == "projects.json"),
               byName[base] == nil {
                byName[base] = entry.data
            }
        }

        // Our package: project.json + assets/<file>.
        if let projectData = byName["project.json"] {
            var result = try importJSON(data: projectData,
                                        refsDir: refsDir)
            var rename: [String: String] = [:]
            var restored = 0
            let referenced = Set(referencedFiles(result.project))
            var seenBases = Set<String>()
            for entry in entries where entry.name.contains("assets/") {
                let base = (entry.name as NSString).lastPathComponent
                guard isSafeBasename(base),
                      referenced.contains(base) else { continue }
                if seenBases.contains(base) {
                    result.warnings.append(
                        "素材 \(base) 在包里重复，只恢复第一份")
                    continue
                }
                seenBases.insert(base)
                let fresh = freshFilename(base)
                do {
                    try entry.data.write(
                        to: refsDir.appendingPathComponent(fresh),
                        options: [.atomic])
                    rename[base] = fresh
                    restored += 1
                } catch {
                    result.warnings.append("素材 \(base) 恢复失败")
                }
            }
            for file in referenced where rename[file] == nil {
                result.warnings.append("素材 \(file) 不在包里，导入后会缺失")
            }
            result.project = renamingFiles(result.project, rename)
            result.kind = "手机工程包"
            result.restoredFiles = restored
            return result
        }

        // Desktop package: projects.json + media files. Restore
        // every media entry, then let the mapping resolve
        // storageKeys to the restored filenames.
        if let projectsData = byName["projects.json"],
           let obj = (try? JSONSerialization.jsonObject(
               with: projectsData)) as? [String: Any] {
            var pathToFresh: [String: String] = [:]
            for entry in entries where entry.name != "projects.json"
                && !entry.name.hasSuffix(".json") {
                let base = (entry.name as NSString).lastPathComponent
                guard isSafeBasename(base) else { continue }
                let fresh = freshFilename(base)
                if (try? entry.data.write(
                    to: refsDir.appendingPathComponent(fresh),
                    options: [.atomic])) != nil {
                    pathToFresh[entry.name] = fresh
                }
            }
            // storageKey -> zip path from the files manifest.
            var storageToPath: [String: String] = [:]
            if let projects = obj["projects"] as? [[String: Any]] {
                for item in projects {
                    for file in (item["files"] as? [[String: Any]] ?? []) {
                        if let key = file["storageKey"] as? String,
                           let path = file["path"] as? String {
                            storageToPath[key] = path
                        }
                    }
                }
            }
            guard let canvas = DesktopMapping.parseDesktopCanvas(
                obj, assetPathForStorageKey: { key in
                    if let path = storageToPath[key] {
                        return pathToFresh[path]
                    }
                    return nil
                })
            else {
                // Do not leave orphan media behind on failure.
                for fresh in pathToFresh.values {
                    try? FileManager.default.removeItem(
                        at: refsDir.appendingPathComponent(fresh))
                }
                throw PackageError(message: "桌面工程包里没有可导入的画布")
            }
            var project = Project(
                name: canvas.title.isEmpty ? "导入的桌面项目" : canvas.title,
                nodes: canvas.nodes, connections: canvas.connections,
                subjects: canvas.subjects)
            var warnings: [String] = []
            if let list = obj["projects"] as? [[String: Any]],
               list.count > 1 {
                warnings.append(
                    "桌面包里有 \(list.count) 个画布，只导入了第一个")
            }
            if let timeline = parseDesktopTimeline(obj, canvas: canvas) {
                project.timeline = timeline.doc
                warnings.append(contentsOf: timeline.warnings)
            }
            project = remapIDs(project)
            // Count only media the imported project actually uses.
            let usedFiles = Set(referencedFiles(project))
            let usedRestored = pathToFresh.values
                .filter { usedFiles.contains($0) }.count
            for (path, fresh) in pathToFresh
            where !usedFiles.contains(fresh) {
                _ = path
                try? FileManager.default.removeItem(
                    at: refsDir.appendingPathComponent(fresh))
            }
            return ImportResult(project: project, kind: "桌面工程包",
                                restoredFiles: usedRestored,
                                warnings: warnings)
        }
        throw PackageError(
            message: "zip 里没有 project.json / projects.json，"
                + "不是 BeefTV 工程包")
    }

    // MARK: Desktop timeline mapping (types/timeline.ts v2)

    /// Inject our timeline into a desktop export envelope as
    /// project.timeline (version 2, ms timings, transitionIn).
    static func withDesktopTimeline(
        _ dict: [String: Any], project: Project) -> [String: Any] {
        var out = dict
        guard var projects = out["projects"] as? [[String: Any]],
              var first = projects.first,
              var proj = first["project"] as? [String: Any]
        else { return out }
        let doc = TimelineOps.sanitized(project.timeline)
        let tracks: [[String: Any]] = doc.tracks.enumerated().map {
            index, track in
            ["id": track.id.uuidString,
             "kind": track.kind.rawValue,
             "label": track.name,
             "order": index,
             "muted": track.muted,
             "visible": !track.muted] as [String: Any]
        }
        var clips: [[String: Any]] = []
        for track in doc.tracks {
            for clip in track.sortedClips {
                var item: [String: Any] = [
                    "id": clip.id.uuidString,
                    "kind": track.kind.rawValue,
                    "nodeId": clip.nodeID?.uuidString ?? "",
                    "trackId": track.id.uuidString,
                    "startMs": Int((clip.start * 1000).rounded()),
                    "durationMs": Int((clip.duration * 1000).rounded()),
                    "title": clip.title,
                    "sourceStartMs": Int((clip.trimStart * 1000).rounded()),
                    "volume": clip.volume,
                    "fadeInMs": Int((clip.fadeIn * 1000).rounded()),
                    "fadeOutMs": Int((clip.fadeOut * 1000).rounded()),
                    "speed": clip.speed,
                ]
                if !clip.text.isEmpty { item["text"] = clip.text }
                if clip.transition != "none" {
                    item["transitionIn"] = [
                        "type": clip.transition == "black"
                            ? "dip_to_black" : "crossfade",
                        "durationMs": 500,
                    ] as [String: Any]
                }
                if let url = clip.sourceURL, !url.isEmpty {
                    item["directMedia"] = [
                        "id": clip.id.uuidString,
                        "kind": track.kind.rawValue,
                        "title": clip.title,
                        "url": url,
                    ] as [String: Any]
                }
                clips.append(item)
            }
        }
        let size = doc.renderSize
        proj["timeline"] = [
            "version": 2,
            "tracks": tracks,
            "clips": clips,
            "durationMs": Int((doc.duration * 1000).rounded()),
            "output": ["width": size.width, "height": size.height,
                       "fps": doc.fps, "burnSubtitles": true,
                       "normalizeLoudness": false] as [String: Any],
        ] as [String: Any]
        first["project"] = proj
        projects[0] = first
        out["projects"] = projects
        return out
    }

    /// Parse desktop project.timeline into our doc. Node links are
    /// resolved by raw-node order (DesktopMapping preserves order,
    /// optionally inserting a group frame at index 0).
    static func parseDesktopTimeline(
        _ obj: Any, canvas: DesktopMapping.ImportedCanvas)
        -> (doc: TimelineDoc, warnings: [String])? {
        guard let root = obj as? [String: Any] else { return nil }
        var proj = root
        if let list = root["projects"] as? [[String: Any]],
           let first = list.first,
           let inner = first["project"] as? [String: Any] {
            proj = inner
        }
        guard let timeline = proj["timeline"] as? [String: Any],
              let rawTracks = timeline["tracks"] as? [[String: Any]],
              let rawClips = timeline["clips"] as? [[String: Any]],
              !rawClips.isEmpty
        else { return nil }
        func num(_ value: Any?) -> Double? {
            if let n = value as? NSNumber { return n.doubleValue }
            if let str = value as? String { return Double(str) }
            return nil
        }
        var warnings: [String] = []
        var tracks: [TimelineTrack] = []
        var trackIDMap: [String: UUID] = [:]
        for raw in rawTracks {
            let kind = TrackKind(
                rawValue: (raw["kind"] as? String) ?? "") ?? .video
            let visible = (raw["visible"] as? Bool) ?? true
            let muted = ((raw["muted"] as? Bool) ?? false) || !visible
            if !visible && kind == .video {
                warnings.append(
                    "桌面时间线有隐藏的视频轨，手机版按静音导入（画面仍显示）")
            }
            let track = TimelineTrack(
                kind: kind,
                name: (raw["label"] as? String)
                    ?? (raw["name"] as? String) ?? kind.label,
                muted: muted)
            tracks.append(track)
            if let oldID = raw["id"] as? String {
                trackIDMap[oldID] = track.id
            }
        }
        if tracks.isEmpty { tracks = TimelineDoc.default.tracks }

        let rawNodes = proj["nodes"] as? [[String: Any]] ?? []
        let offset = max(0, canvas.nodes.count - rawNodes.count)
        var nodeByRawID: [String: CanvasNode] = [:]
        for (i, raw) in rawNodes.enumerated() {
            guard let oldID = raw["id"] as? String,
                  i + offset < canvas.nodes.count else { continue }
            nodeByRawID[oldID] = canvas.nodes[i + offset]
        }

        var dropped = 0
        for raw in rawClips {
            let kind = TrackKind(
                rawValue: (raw["kind"] as? String) ?? "") ?? .video
            let trackID = (raw["trackId"] as? String)
                .flatMap { trackIDMap[$0] }
                ?? tracks.first(where: { $0.kind == kind })?.id
            guard let trackID,
                  let ti = tracks.firstIndex(where: { $0.id == trackID })
            else { dropped += 1; continue }
            let node = (raw["nodeId"] as? String)
                .flatMap { nodeByRawID[$0] }
            let direct = raw["directMedia"] as? [String: Any]
            var transition = "none"
            if let t = raw["transitionIn"] as? [String: Any] {
                switch t["type"] as? String {
                case "crossfade": transition = "crossfade"
                case "dip_to_black": transition = "black"
                default: break
                }
            }
            let clip = TimelineClip(
                trackID: trackID, nodeID: node?.id,
                title: (raw["title"] as? String) ?? node?.title ?? "",
                start: (num(raw["startMs"]) ?? 0) / 1000,
                duration: max(0.1, (num(raw["durationMs"]) ?? 3000) / 1000),
                trimStart: (num(raw["sourceStartMs"]) ?? 0) / 1000,
                speed: num(raw["speed"]) ?? 1,
                volume: num(raw["volume"]) ?? 1,
                fadeIn: (num(raw["fadeInMs"]) ?? 0) / 1000,
                fadeOut: (num(raw["fadeOutMs"]) ?? 0) / 1000,
                text: (raw["text"] as? String) ?? "",
                sourceURL: (direct?["url"] as? String)
                    ?? node?.resultURL,
                sourceFile: node?.localResultFile ?? node?.audioFile,
                transition: transition)
            tracks[ti].clips.append(clip)
        }
        if dropped > 0 {
            warnings.append("桌面时间线有 \(dropped) 个片段找不到轨道，已跳过")
        }
        var doc = TimelineDoc(tracks: tracks)
        if let output = timeline["output"] as? [String: Any] {
            if let fps = num(output["fps"]) {
                doc.fps = max(1, min(60, Int(fps)))
            }
            if let w = num(output["width"]),
               let h = num(output["height"]), w > 0, h > 0 {
                let ratio = w / h
                let candidates: [(String, Double)] = [
                    ("9:16", 9.0 / 16), ("16:9", 16.0 / 9),
                    ("1:1", 1), ("4:3", 4.0 / 3), ("3:4", 3.0 / 4),
                    ("21:9", 21.0 / 9), ("2:3", 2.0 / 3),
                    ("3:2", 3.0 / 2), ("4:5", 4.0 / 5),
                    ("5:4", 5.0 / 4),
                ]
                doc.aspectRatio = candidates.min {
                    abs($0.1 - ratio) < abs($1.1 - ratio)
                }?.0 ?? "9:16"
            }
        }
        return (TimelineOps.sanitized(doc), warnings)
    }

    /// Parse a group file for insertion into an existing canvas.
    /// Positions are as stored (frame at origin); caller offsets.
    static func importGroup(data: Data) throws
        -> DesktopMapping.ImportedCanvas {
        guard let obj = try? JSONSerialization.jsonObject(with: data),
              let canvas = DesktopMapping.parseDesktopCanvas(obj),
              !canvas.nodes.isEmpty
        else {
            throw PackageError(
                message: "认不出这个分组文件（需要 .beeftv-group.json）")
        }
        return canvas
    }

    // MARK: ID / file remapping

    private static func isSafeBasename(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains("\\")
            && name != "." && name != ".." && !name.hasPrefix(".")
    }

    private static func freshFilename(_ base: String) -> String {
        let ext = (base as NSString).pathExtension
        let stem = UUID().uuidString.lowercased()
        return ext.isEmpty ? "import-\(stem)-\(base)"
            : "import-\(stem).\(ext)"
    }

    /// Fresh IDs for project/nodes/connections/subjects/timeline,
    /// with every internal reference following the remap. Running
    /// states reset to idle (an imported task is not running here).
    static func remapIDs(_ source: Project) -> Project {
        var project = source
        project.id = UUID()
        project.createdAt = Date()
        project.updatedAt = Date()
        var nodeMap: [UUID: UUID] = [:]
        for node in source.nodes { nodeMap[node.id] = UUID() }
        var subjectMap: [UUID: UUID] = [:]
        project.subjects = source.subjects.map { card in
            var m = card
            m.id = UUID()
            subjectMap[card.id] = m.id
            return m
        }
        project.nodes = source.nodes.map { node in
            var m = node
            m.id = nodeMap[node.id] ?? UUID()
            m.groupID = node.groupID.flatMap { nodeMap[$0] }
            m.subjectID = node.subjectID.flatMap { subjectMap[$0] }
            if m.status == .running || m.status == .queued {
                m.status = m.hasResult ? .done : .idle
                m.progress = m.hasResult ? 100 : 0
            }
            m.shots = node.shots.map { shot in
                var sh = shot
                sh.id = UUID()
                sh.imageNodeID = shot.imageNodeID.flatMap { nodeMap[$0] }
                sh.videoNodeID = shot.videoNodeID.flatMap { nodeMap[$0] }
                if sh.status == "running" || sh.status == "queued" {
                    sh.status = "idle"
                }
                return sh
            }
            return m
        }
        project.connections = source.connections.compactMap { conn in
            guard let from = nodeMap[conn.from],
                  let to = nodeMap[conn.to] else { return nil }
            return Connection(from: from, to: to)
        }
        project.timeline.tracks = source.timeline.tracks.map { track in
            var t = track
            t.id = UUID()
            t.clips = track.clips.map { clip in
                var c = clip
                c.id = UUID()
                c.trackID = t.id
                c.nodeID = clip.nodeID.flatMap { nodeMap[$0] }
                return c
            }
            return t
        }
        return project.sanitizedForPersistence()
    }

    /// Point every local-file reference at its restored filename.
    static func renamingFiles(_ source: Project,
                              _ rename: [String: String]) -> Project {
        guard !rename.isEmpty else { return source }
        var project = source
        func map(_ file: String?) -> String? {
            guard let file else { return nil }
            return rename[file] ?? file
        }
        for i in project.nodes.indices {
            project.nodes[i].referenceFile =
                map(project.nodes[i].referenceFile)
            project.nodes[i].lastFrameFile =
                map(project.nodes[i].lastFrameFile)
            project.nodes[i].audioFile = map(project.nodes[i].audioFile)
            project.nodes[i].localResultFile =
                map(project.nodes[i].localResultFile)
        }
        for i in project.subjects.indices {
            project.subjects[i].refFiles =
                project.subjects[i].refFiles.map { rename[$0] ?? $0 }
        }
        for ti in project.timeline.tracks.indices {
            for ci in project.timeline.tracks[ti].clips.indices {
                project.timeline.tracks[ti].clips[ci].sourceFile =
                    map(project.timeline.tracks[ti].clips[ci].sourceFile)
            }
        }
        return project
    }
}
