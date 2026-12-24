import Foundation
import CoreGraphics

/// Phase 5 pure logic: media-tool geometry (grid split / crop /
/// compare / panorama), color-adjust parameters, generation-history
/// bookkeeping, export-package manifest, and desktop (upstream
/// BeefTV web) canvas JSON mapping both ways. Foundation +
/// CoreGraphics only so CI self-tests compile and exercise it before
/// every IPA build. Pixel work lives in MediaProcessing.swift,
/// file/zip IO in ProjectPackage.swift.
///
/// Desktop shapes (skimmed from upstream/, best-effort interop):
///  - group file: {format:"beeftv-group-template", version:1,
///    exportedAt, template:{id,title,nodeCount,connectionCount,
///    runnableCount,createdAt,updatedAt,group,nodes,connections}}
///    (web/src/lib/canvas/canvas-group-template.ts)
///  - project zip: projects.json {app:"infinite-canvas", version:4,
///    exportedAt, projects:[{project, files:[{storageKey,path,
///    mimeType,bytes}]}]} + media under projects/<id>/files/
///    (web/src/lib/canvas/canvas-export.ts)
///  - node: {id,type,title,position:{x,y},width,height,parentId?,
///    metadata:{prompt,content,storageKey,size,seconds,
///    generateAudio,frame:{collapsed,expandedWidth,expandedHeight},
///    storyboard:{rows:[...]}, ...}} (web/src/types/canvas.ts)
///  - connection: {id,fromNodeId,toNodeId}

// MARK: - Grid split / crop / compare / panorama geometry

enum MediaMath {
    /// 宫格 presets offered by the UI: total tiles -> (cols, rows).
    static let gridPresets: [(tiles: Int, cols: Int, rows: Int)] = [
        (4, 2, 2), (9, 3, 3), (16, 4, 4), (25, 5, 5),
    ]

    static func gridDimensions(tiles: Int) -> (cols: Int, rows: Int) {
        if let preset = gridPresets.first(where: { $0.tiles == tiles }) {
            return (preset.cols, preset.rows)
        }
        let side = max(1, Int(Double(max(1, tiles)).squareRoot().rounded()))
        return (side, side)
    }

    /// Tile rects in row-major order covering `size` exactly; the
    /// last column/row absorbs rounding so tiles never overlap or
    /// leave gaps. Degenerate input returns [].
    static func gridSplitRects(cols: Int, rows: Int, size: CGSize) -> [CGRect] {
        guard cols > 0, rows > 0, size.width > 0, size.height > 0,
              size.width.isFinite, size.height.isFinite else { return [] }
        var rects: [CGRect] = []
        rects.reserveCapacity(cols * rows)
        for row in 0..<rows {
            let y0 = (size.height * CGFloat(row) / CGFloat(rows)).rounded()
            let y1 = row == rows - 1 ? size.height
                : (size.height * CGFloat(row + 1) / CGFloat(rows)).rounded()
            for col in 0..<cols {
                let x0 = (size.width * CGFloat(col) / CGFloat(cols)).rounded()
                let x1 = col == cols - 1 ? size.width
                    : (size.width * CGFloat(col + 1) / CGFloat(cols)).rounded()
                rects.append(CGRect(x: x0, y: y0,
                                    width: max(0, x1 - x0),
                                    height: max(0, y1 - y0)))
            }
        }
        return rects
    }

    /// Crop aspect presets: label -> width/height (nil = free).
    static let cropAspects: [(label: String, ratio: CGFloat?)] = [
        ("自由", nil), ("1:1", 1), ("4:3", 4.0 / 3.0), ("3:4", 3.0 / 4.0),
        ("16:9", 16.0 / 9.0), ("9:16", 9.0 / 16.0), ("3:2", 3.0 / 2.0),
        ("2:3", 2.0 / 3.0), ("21:9", 21.0 / 9.0),
    ]

    static func aspectRatio(forLabel label: String) -> CGFloat? {
        cropAspects.first(where: { $0.label == label })?.ratio
    }

    /// Largest centered rect of `aspect` (w/h) inside `size`;
    /// aspect nil or invalid returns the full rect.
    static func cropRect(size: CGSize, aspect: CGFloat?) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        guard let aspect, aspect > 0, aspect.isFinite else {
            return CGRect(origin: .zero, size: size)
        }
        let current = size.width / size.height
        if current > aspect {
            let w = size.height * aspect
            return CGRect(x: (size.width - w) / 2, y: 0,
                          width: w, height: size.height)
        }
        let h = size.width / aspect
        return CGRect(x: 0, y: (size.height - h) / 2,
                      width: size.width, height: h)
    }

    /// Keep a user-dragged crop rect inside `bounds`, at least
    /// `minSide` on each side, optionally locked to `aspect` (w/h,
    /// height derived from width, then re-clamped).
    static func clampCropRect(_ rect: CGRect, in bounds: CGSize,
                              aspect: CGFloat? = nil,
                              minSide: CGFloat = 24) -> CGRect {
        guard bounds.width > 0, bounds.height > 0 else { return .zero }
        var r = rect.standardized
        if !r.origin.x.isFinite { r.origin.x = 0 }
        if !r.origin.y.isFinite { r.origin.y = 0 }
        if !r.size.width.isFinite || r.size.width <= 0 {
            r.size.width = bounds.width / 2
        }
        if !r.size.height.isFinite || r.size.height <= 0 {
            r.size.height = bounds.height / 2
        }
        r.size.width = min(max(r.size.width, minSide), bounds.width)
        if let aspect, aspect > 0, aspect.isFinite {
            r.size.height = r.size.width / aspect
            if r.size.height > bounds.height {
                r.size.height = bounds.height
                r.size.width = r.size.height * aspect
            }
            if r.size.height < minSide {
                r.size.height = min(minSide, bounds.height)
                r.size.width = min(r.size.height * aspect, bounds.width)
            }
        } else {
            r.size.height = min(max(r.size.height, minSide), bounds.height)
        }
        r.origin.x = min(max(r.origin.x, 0), bounds.width - r.size.width)
        r.origin.y = min(max(r.origin.y, 0), bounds.height - r.size.height)
        return r
    }

    /// Compare-slider fraction from a touch x inside a view width.
    static func compareFraction(x: CGFloat, width: CGFloat) -> CGFloat {
        guard width > 0, x.isFinite else { return 0.5 }
        return min(1, max(0, x / width))
    }

    // Panorama (equirect): yaw wraps at ±180, pitch clamps to ±85
    // so the view never flips over the poles.
    static func clampYaw(_ yaw: Double) -> Double {
        guard yaw.isFinite else { return 0 }
        var y = yaw.truncatingRemainder(dividingBy: 360)
        if y > 180 { y -= 360 }
        if y < -180 { y += 360 }
        return y
    }

    static func clampPitch(_ pitch: Double) -> Double {
        guard pitch.isFinite else { return 0 }
        return min(85, max(-85, pitch))
    }

    static func clampFOV(_ fov: Double) -> Double {
        guard fov.isFinite else { return 75 }
        return min(120, max(30, fov))
    }

    /// Source rect of an equirect image for one viewing direction.
    /// The visible window is fov/360 of the width, centered on yaw;
    /// when it would wrap past an edge it is clamped inside (the
    /// preview is an offset rendering, not a true projection).
    static func panoramaRect(size: CGSize, yaw: Double, pitch: Double,
                             fov: Double = 75) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        let w = size.width * CGFloat(clampFOV(fov) / 360)
        let h = min(size.height, w * 0.75)
        let centerX = size.width * CGFloat((clampYaw(yaw) + 180) / 360)
        let centerY = size.height * CGFloat((90 - clampPitch(pitch)) / 180)
        let x = min(max(centerX - w / 2, 0), size.width - w)
        let y = min(max(centerY - h / 2, 0), size.height - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Source segments for one viewing direction. Unlike
    /// panoramaRect (single clamped rect), a window crossing the
    /// ±180 seam returns two segments — right edge first, then the
    /// wrapped left edge — so yaw 180 is really centred on the
    /// seam instead of clamped to ~135. Stitch horizontally.
    static func panoramaSegments(size: CGSize, yaw: Double,
                                 pitch: Double, fov: Double = 75)
        -> [CGRect] {
        guard size.width > 0, size.height > 0 else { return [] }
        let w = size.width * CGFloat(clampFOV(fov) / 360)
        let h = min(size.height, w * 0.75)
        let centerX = size.width * CGFloat((clampYaw(yaw) + 180) / 360)
        let centerY = size.height * CGFloat((90 - clampPitch(pitch)) / 180)
        let y = min(max(centerY - h / 2, 0), size.height - h)
        var x = centerX - w / 2
        if x < 0 { x += size.width }
        if x + w <= size.width {
            return [CGRect(x: x, y: y, width: w, height: h)]
        }
        let firstWidth = size.width - x
        return [
            CGRect(x: x, y: y, width: firstWidth, height: h),
            CGRect(x: 0, y: y, width: w - firstWidth, height: h),
        ]
    }

    /// Four-direction export windows （前/右/后/左）, quarter-width
    /// slices centered at yaw 0/90/180/-90. 后 crosses the seam and
    /// therefore has two segments.
    static func panoramaDirectionSegments(size: CGSize)
        -> [(label: String, segments: [CGRect])] {
        [("前", 0.0), ("右", 90.0), ("后", 180.0), ("左", -90.0)].map {
            (label: $0.0,
             segments: panoramaSegments(size: size, yaw: $0.1,
                                        pitch: 0, fov: 90))
        }
    }

    /// Legacy single-rect form (clamped, seam-inaccurate); kept for
    /// callers that cannot stitch. Prefer panoramaSegments.
    static func panoramaDirectionRects(size: CGSize)
        -> [(label: String, rect: CGRect)] {
        [("前", 0.0), ("右", 90.0), ("后", 180.0), ("左", -90.0)].map {
            (label: $0.0,
             rect: panoramaRect(size: size, yaw: $0.1, pitch: 0, fov: 90))
        }
    }
}

// MARK: - Color adjust parameters

struct ColorAdjustParams: Codable, Equatable {
    var brightness: Double = 0     // -0.5...0.5, CIColorControls
    var contrast: Double = 1       // 0.5...1.5
    var saturation: Double = 1     // 0...2
    var temperature: Double = 0    // -1 cool ... 1 warm (CITemperatureAndTint)

    static let identity = ColorAdjustParams()

    var isIdentity: Bool { clamped() == .identity }

    func clamped() -> ColorAdjustParams {
        func clamp(_ v: Double, _ lo: Double, _ hi: Double,
                   _ fallback: Double) -> Double {
            v.isFinite ? min(hi, max(lo, v)) : fallback
        }
        return ColorAdjustParams(
            brightness: clamp(brightness, -0.5, 0.5, 0),
            contrast: clamp(contrast, 0.5, 1.5, 1),
            saturation: clamp(saturation, 0, 2, 1),
            temperature: clamp(temperature, -1, 1, 0))
    }

    /// CITemperatureAndTint neutral target for a temperature value:
    /// 6500K is neutral; warm lowers the target, cool raises it.
    var temperatureKelvin: Double {
        6500 - clamped().temperature * 2500
    }
}

// MARK: - Image transform ops (recorded recipe, applied in order)

enum ImageTransformOp: String, Codable, CaseIterable {
    case rotateLeft, rotateRight, flipHorizontal, flipVertical
    var label: String {
        switch self {
        case .rotateLeft: return "左转 90°"
        case .rotateRight: return "右转 90°"
        case .flipHorizontal: return "水平翻转"
        case .flipVertical: return "垂直翻转"
        }
    }
    /// Net quarter-turns clockwise for a sequence of ops.
    static func netQuarterTurns(_ ops: [ImageTransformOp]) -> Int {
        var turns = 0
        for op in ops {
            if op == .rotateRight { turns += 1 }
            if op == .rotateLeft { turns -= 1 }
        }
        return ((turns % 4) + 4) % 4
    }
}

// MARK: - Generation history

enum HistoryLogic {
    static let cap = 12

    /// Append the outgoing primary result to history (newest last),
    /// skipping empties/duplicates of the tail, capped.
    static func appending(previous: String?, to history: [String],
                          cap: Int = cap) -> [String] {
        guard let previous,
              !previous.trimmingCharacters(in: .whitespaces).isEmpty
        else { return history }
        var out = history.filter { $0 != previous }
        out.append(previous)
        if out.count > cap { out.removeFirst(out.count - cap) }
        return out
    }
}

// MARK: - Export package manifest

struct PackageManifest: Codable, Equatable {
    var format: String = "beeftv-mobile-project"
    var version: Int = 1
    var exportedAt: Date = Date()
    var projectName: String = ""
    var nodeCount: Int = 0
    var subjectCount: Int = 0
    var assetFiles: [String] = []   // paths inside the zip, assets/<file>

    static func encode(_ manifest: PackageManifest) -> Data? {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? enc.encode(manifest)
    }

    static func decode(_ data: Data) -> PackageManifest? {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(PackageManifest.self, from: data)
    }
}

// MARK: - Desktop canvas JSON mapping (best-effort, tolerant)

enum DesktopMapping {
    // Our kind -> desktop type. Subject cards have no desktop node
    // type of their own (entity metadata on image nodes upstream);
    // they export as text carrying the setting, and import back
    // only when entity metadata is present.
    static func desktopType(for kind: NodeKind) -> String {
        switch kind {
        case .text: return "text"
        case .image: return "image"
        case .video: return "video"
        case .storyboard: return "script"
        case .audio: return "audio"
        case .subject: return "text"
        case .markdown: return "markdown"
        case .group: return "frame"
        case .director: return "director"
        }
    }

    /// Desktop type (or Chinese label) -> our kind. Unknown desktop
    /// types (drawing/svg/html/panorama/compare/chart/…)
    /// degrade to text so nothing is silently dropped.
    static func kind(forDesktopType raw: String) -> NodeKind {
        switch raw.lowercased() {
        case "image", "图片", "panorama", "compare", "colorgrade",
             "upscale", "media-conversion": return .image
        case "video", "视频": return .video
        case "script", "storyboard", "分镜脚本", "分镜", "batch-table":
            return .storyboard
        case "audio", "音频": return .audio
        case "markdown": return .markdown
        case "frame", "group", "分组": return .group
        case "subject", "主体卡", "character", "entity": return .subject
        case "director", "导演台", "director-v2": return .director
        default: return .text
        }
    }

    private static func iso(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        return f.string(from: date)
    }

    /// One node -> desktop CanvasNodeData dict.
    static func desktopNodeDict(_ node: CanvasNode,
                                subjects: [SubjectCard] = [])
        -> [String: Any] {
        var meta: [String: Any] = [:]
        if !node.prompt.isEmpty {
            meta["prompt"] = node.prompt
            if node.kind == .text || node.kind == .markdown
                || node.kind == .subject {
                meta["content"] = node.prompt
            }
        }
        if let url = node.resultURL, !url.isEmpty {
            meta["content"] = url
            meta["status"] = "success"
        }
        if !node.historyURLs.isEmpty {
            meta["imageHistory"] = node.historyURLs.map {
                ["content": $0] as [String: Any]
            }
        }
        if node.kind == .image || node.kind == .video {
            meta["size"] = node.aspectRatio
            if node.count > 1 { meta["count"] = node.count }
            if let seed = node.seed { meta["seed"] = seed }
            if !node.negativePrompt.isEmpty {
                meta["negativePrompt"] = node.negativePrompt
            }
        }
        if node.kind == .video {
            meta["seconds"] = String(node.duration)
            meta["generateAudio"] = node.generateAudio ? "true" : "false"
        }
        if node.kind == .audio {
            meta["audioVoice"] = node.voice
            meta["audioEmotion"] = node.emotion
            meta["audioSpeed"] = String(node.speed)
        }
        if node.kind == .group {
            meta["frame"] = [
                "collapsed": node.collapsed,
                "expandedWidth": node.groupW,
                "expandedHeight": node.groupH,
            ] as [String: Any]
        }
        if node.kind == .storyboard {
            meta["storyboard"] = [
                "rows": node.shots.map { shot in
                    [
                        "id": shot.id.uuidString,
                        "shotNumber": shot.no,
                        "durationSeconds": shot.duration,
                        "plotDescription": shot.visual,
                        "dialogue": shot.dialogue,
                        "imageGenerationPrompt": shot.imagePrompt,
                        "videoMotionPrompt": shot.videoPrompt,
                        "negativePrompt": "",
                    ] as [String: Any]
                },
                "visibleColumns": [String](),
                "referenceNodeIds": [String](),
            ] as [String: Any]
            if !node.scriptText.isEmpty {
                meta["content"] = node.scriptText
            }
        }
        if node.kind == .subject,
           let card = subjects.first(where: { $0.id == node.subjectID }) {
            meta["entityCategory"] = card.kind == "场景" ? "environment"
                : (card.kind == "道具" ? "prop" : "character")
            meta["characterName"] = card.name
            meta["characterPrompt"] = card.desc
            meta["entityVersion"] = card.version
            meta["entityLocked"] = card.locked
        }
        // Mobile-only fields ride along so a phone->desktop->phone
        // round trip keeps them; desktop ignores unknown keys.
        var mobile: [String: Any] = ["kind": node.kind.rawValue]
        if node.kind == .director, !node.directorJSON.isEmpty {
            mobile["directorJSON"] = node.directorJSON
        }
        if node.favorite { mobile["favorite"] = true }
        if let file = node.localResultFile { mobile["localResultFile"] = file }
        if let file = node.referenceFile { mobile["referenceFile"] = file }
        if let file = node.audioFile { mobile["audioFile"] = file }
        meta["beeftvMobile"] = mobile

        var dict: [String: Any] = [
            "id": node.id.uuidString,
            "type": desktopType(for: node.kind),
            "title": node.title,
            "position": ["x": node.x, "y": node.y],
            "width": node.kind == .group ? node.groupW : 210,
            "height": node.kind == .group ? node.groupH : 250,
            "metadata": meta,
        ]
        if let gid = node.groupID { dict["parentId"] = gid.uuidString }
        return dict
    }

    /// Whole project -> desktop CanvasProject dict.
    static func desktopProjectDict(_ project: Project) -> [String: Any] {
        [
            "id": project.id.uuidString,
            "title": project.name,
            "createdAt": iso(project.createdAt),
            "updatedAt": iso(project.updatedAt),
            "nodes": project.nodes.map {
                desktopNodeDict($0, subjects: project.subjects)
            },
            "connections": project.connections.map { conn in
                ["id": conn.id.uuidString,
                 "fromNodeId": conn.from.uuidString,
                 "toNodeId": conn.to.uuidString] as [String: Any]
            },
            "chatSessions": [Any](),
            "activeChatId": NSNull(),
            "backgroundMode": "dark",
            "showImageInfo": true,
            "viewport": ["x": 0, "y": 0, "k": 1],
        ]
    }

    /// Desktop project-zip projects.json envelope (version 4).
    static func desktopExportFileDict(
        project: Project,
        files: [[String: Any]] = []) -> [String: Any] {
        [
            "app": "infinite-canvas",
            "version": 4,
            "exportedAt": iso(Date()),
            "projects": [
                ["project": desktopProjectDict(project),
                 "files": files] as [String: Any],
            ],
        ]
    }

    /// .beeftv-group.json envelope for a group node + members, or
    /// for an ad-hoc selection (synthetic frame around them).
    /// Positions are normalized to the frame origin like upstream.
    static func groupTemplateDict(title: String, group: CanvasNode,
                                  members: [CanvasNode],
                                  connections: [Connection],
                                  subjects: [SubjectCard] = [])
        -> [String: Any] {
        var groupDict = desktopNodeDict(group, subjects: subjects)
        groupDict["title"] = title
        groupDict["position"] = ["x": 0, "y": 0]
        groupDict.removeValue(forKey: "parentId")
        let memberIDs = Set(members.map { $0.id })
        let nodes = members.map { member -> [String: Any] in
            var d = desktopNodeDict(member, subjects: subjects)
            d["position"] = ["x": member.x - group.x,
                             "y": member.y - group.y]
            d["parentId"] = group.id.uuidString
            return d
        }
        let conns = connections
            .filter { memberIDs.contains($0.from) && memberIDs.contains($0.to) }
            .map { conn in
                ["id": conn.id.uuidString,
                 "fromNodeId": conn.from.uuidString,
                 "toNodeId": conn.to.uuidString] as [String: Any]
            }
        let runnable = members.filter { $0.kind.isGeneratable }.count
        let now = iso(Date())
        return [
            "format": "beeftv-group-template",
            "version": 1,
            "exportedAt": now,
            "template": [
                "id": "gtpl-\(UUID().uuidString.prefix(12).lowercased())",
                "title": title,
                "nodeCount": members.count,
                "connectionCount": conns.count,
                "runnableCount": runnable,
                "createdAt": now,
                "updatedAt": now,
                "group": groupDict,
                "nodes": nodes,
                "connections": conns,
            ] as [String: Any],
        ]
    }

    // MARK: Import (tolerant)

    private static func str(_ dict: [String: Any], _ keys: [String]) -> String {
        for key in keys {
            if let v = dict[key] as? String,
               !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return v
            }
        }
        return ""
    }

    private static func num(_ value: Any?) -> Double? {
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }

    private static func bool(_ value: Any?) -> Bool? {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        if let s = value as? String {
            if ["true", "yes", "1"].contains(s.lowercased()) { return true }
            if ["false", "no", "0"].contains(s.lowercased()) { return false }
        }
        return nil
    }

    struct ImportedCanvas {
        var title: String = ""
        var nodes: [CanvasNode] = []
        var connections: [Connection] = []
        var subjects: [SubjectCard] = []
    }

    /// Parse any desktop-ish canvas object: export envelope
    /// ({app,projects:[{project}]}), bare CanvasProject, group
    /// template envelope/bare template, {nodes,connections}, or a
    /// bare node array. IDs are remapped to fresh UUIDs; parentId
    /// group membership and connections follow the remap.
    /// `assetPathForStorageKey` resolves a desktop storageKey to a
    /// local refs filename when the caller extracted zip media.
    static func parseDesktopCanvas(
        _ obj: Any,
        assetPathForStorageKey: (String) -> String? = { _ in nil })
        -> ImportedCanvas? {
        var root: [String: Any]? = obj as? [String: Any]
        if let array = obj as? [Any] {
            root = ["nodes": array]
        }
        guard var dict = root else { return nil }

        // Export envelope: take the first project.
        if let projects = dict["projects"] as? [[String: Any]],
           let first = projects.first {
            if let project = first["project"] as? [String: Any] {
                dict = project
            } else {
                dict = first
            }
        }
        // Group template envelope / bare template.
        var groupDict: [String: Any]? = nil
        if let template = dict["template"] as? [String: Any] {
            groupDict = template["group"] as? [String: Any]
            var merged = template
            merged["title"] = str(template, ["title"])
            dict = merged
        } else if let group = dict["group"] as? [String: Any],
                  dict["nodes"] != nil {
            groupDict = group
        }

        guard let rawNodes = dict["nodes"] as? [[String: Any]],
              !rawNodes.isEmpty || groupDict != nil else { return nil }

        var allRaw = rawNodes
        if let groupDict,
           !rawNodes.contains(where: {
               ($0["id"] as? String) == (groupDict["id"] as? String)
           }) {
            allRaw.insert(groupDict, at: 0)
        }

        var idMap: [String: UUID] = [:]
        for raw in allRaw {
            let old = str(raw, ["id"])
            if !old.isEmpty, idMap[old] == nil { idMap[old] = UUID() }
        }

        var subjects: [SubjectCard] = []
        var nodes: [CanvasNode] = []
        for (index, raw) in allRaw.enumerated() {
            let meta = raw["metadata"] as? [String: Any] ?? [:]
            let data = raw["data"] as? [String: Any] ?? [:]
            let mobile = meta["beeftvMobile"] as? [String: Any] ?? [:]
            let rawType = str(raw, ["type", "kind"])
            var kind = kind(forDesktopType: rawType)
            if let mobileKind = mobile["kind"] as? String,
               let parsed = NodeKind(rawValue: mobileKind) {
                kind = parsed
            }
            // Entity metadata on a text/image node = subject card.
            let entityName = str(meta, ["characterName"])
            if kind != .subject, !entityName.isEmpty,
               meta["entityCategory"] != nil {
                kind = .subject
            }
            let position = raw["position"] as? [String: Any] ?? [:]
            let x = num(position["x"]) ?? num(raw["x"])
                ?? Double(40 + (index % 3) * 280)
            let y = num(position["y"]) ?? num(raw["y"])
                ?? Double(60 + (index / 3) * 300)
            let title = str(raw, ["title", "name"])
            var prompt = str(meta, ["prompt", "composerContent"])
            if prompt.isEmpty { prompt = str(data, ["prompt"]) }
            if prompt.isEmpty, kind == .text || kind == .markdown
                || kind == .audio || kind == .subject {
                prompt = str(meta, ["content"])
                if prompt.isEmpty { prompt = str(raw, ["content", "text"]) }
            }
            var node = CanvasNode(
                id: idMap[str(raw, ["id"])] ?? UUID(),
                kind: kind,
                title: title.isEmpty ? "\(kind.label)节点" : title,
                prompt: prompt, x: x, y: y)
            let parent = str(raw, ["parentId"])
            if !parent.isEmpty {
                node.groupID = idMap[parent]
            }
            // Result media: http(s) content stays a URL; storageKey
            // resolves to an extracted local file when available.
            let content = str(meta, ["content"])
            if kind == .image || kind == .video {
                if content.hasPrefix("http://")
                    || content.hasPrefix("https://") {
                    node.resultURL = content
                    node.status = .done
                }
                let storageKey = str(meta, ["storageKey"])
                if !storageKey.isEmpty,
                   let file = assetPathForStorageKey(storageKey) {
                    node.localResultFile = file
                    node.status = .done
                }
                let size = str(meta, ["size", "aspectRatio"])
                if !size.isEmpty,
                   ParamCompat.aspectOptions.contains(size) {
                    node.aspectRatio = size
                }
                if let count = num(meta["count"]) {
                    node.count = ParamCompat.clampCount(Int(count))
                }
                if let seed = num(meta["seed"]) { node.seed = Int(seed) }
                node.negativePrompt = str(meta, ["negativePrompt"])
                if let history = meta["imageHistory"] as? [[String: Any]] {
                    node.historyURLs = history.compactMap { item in
                        let url = str(item, ["content", "url"])
                        return url.hasPrefix("http") ? url : nil
                    }
                }
            }
            if kind == .video {
                if let seconds = num(meta["seconds"])
                    ?? num(meta["durationSeconds"])
                    ?? num(meta["duration"]) {
                    node.duration = max(4, min(30, Int(seconds)))
                }
                if let audio = bool(meta["generateAudio"]) {
                    node.generateAudio = audio
                }
            }
            if kind == .audio {
                let voice = str(meta, ["audioVoice", "voice"])
                if !voice.isEmpty { node.voice = voice }
                let emotion = str(meta, ["audioEmotion", "emotion"])
                if !emotion.isEmpty { node.emotion = emotion }
                if let speed = num(meta["audioSpeed"]) {
                    node.speed = min(2, max(0.5, speed))
                }
                let storageKey = str(meta, ["storageKey"])
                if !storageKey.isEmpty,
                   let file = assetPathForStorageKey(storageKey) {
                    node.audioFile = file
                    node.status = .done
                }
            }
            if kind == .group {
                let frame = meta["frame"] as? [String: Any] ?? [:]
                node.groupW = num(frame["expandedWidth"])
                    ?? num(raw["width"]) ?? 520
                node.groupH = num(frame["expandedHeight"])
                    ?? num(raw["height"]) ?? 420
                node.collapsed = bool(frame["collapsed"]) ?? false
            }
            if kind == .storyboard {
                let board = meta["storyboard"] as? [String: Any] ?? [:]
                let rows = (board["rows"] as? [[String: Any]])
                    ?? (meta["rows"] as? [[String: Any]]) ?? []
                node.shots = ShotOps.renumber(rows.enumerated().map {
                    i, row in
                    Shot(
                        no: Int(num(row["shotNumber"]) ?? Double(i + 1)),
                        visual: str(row, ["plotDescription", "visual",
                                          "画面", "description"]),
                        dialogue: str(row, ["dialogue", "台词"]),
                        imagePrompt: str(row, ["imageGenerationPrompt",
                                               "imagePrompt",
                                               "image_prompt"]),
                        videoPrompt: str(row, ["videoMotionPrompt",
                                               "videoPrompt",
                                               "video_prompt"]),
                        duration: max(4, min(15, Int(
                            num(row["durationSeconds"])
                                ?? num(row["duration"]) ?? 6))),
                        subjectRefs: str(row, ["subjects",
                                               "subjectRefs"]))
                })
                let script = str(meta, ["content", "scriptText"])
                if !script.isEmpty { node.scriptText = script }
            }
            if kind == .subject {
                let category = str(meta, ["entityCategory"])
                let cardKind = category == "environment" ? "场景"
                    : (category == "prop" ? "道具" : "角色")
                let card = SubjectCard(
                    name: entityName.isEmpty ? node.title : entityName,
                    kind: cardKind,
                    desc: str(meta, ["characterPrompt", "desc"])
                        .isEmpty ? prompt
                        : str(meta, ["characterPrompt", "desc"]),
                    version: Int(num(meta["entityVersion"]) ?? 1),
                    locked: bool(meta["entityLocked"]) ?? false)
                subjects.append(card)
                node.subjectID = card.id
                if node.prompt.isEmpty { node.prompt = card.desc }
            }
            if let favorite = bool(mobile["favorite"]) {
                node.favorite = favorite
            }
            if let file = mobile["localResultFile"] as? String,
               node.localResultFile == nil {
                node.localResultFile = file
            }
            if let file = mobile["referenceFile"] as? String {
                node.referenceFile = file
            }
            if let file = mobile["audioFile"] as? String,
               node.audioFile == nil {
                node.audioFile = file
            }
            if let scene = mobile["directorJSON"] as? String {
                node.directorJSON = scene
            }
            nodes.append(node)
        }
        // Group membership only counts when the parent is a group.
        let groupIDs = Set(nodes.filter { $0.kind == .group }.map { $0.id })
        for i in nodes.indices {
            if let gid = nodes[i].groupID, !groupIDs.contains(gid) {
                nodes[i].groupID = nil
            }
        }
        var connections: [Connection] = []
        let rawConns = (dict["connections"] as? [[String: Any]])
            ?? (dict["edges"] as? [[String: Any]]) ?? []
        for raw in rawConns {
            let from = str(raw, ["fromNodeId", "from", "source"])
            let to = str(raw, ["toNodeId", "to", "target"])
            guard let f = idMap[from], let t = idMap[to], f != t,
                  !connections.contains(where: {
                      $0.from == f && $0.to == t
                  }) else { continue }
            connections.append(Connection(from: f, to: t))
        }
        return ImportedCanvas(
            title: str(dict, ["title", "name"]),
            nodes: nodes, connections: connections, subjects: subjects)
    }
}


// MARK: - Asset result deletion (pure, shared by AssetsView)

enum AssetLogic {
    /// Remove one asset result from a node copy.
    /// resultKey: "local" / "audio" / "history-<index>" / result index.
    /// Returns the mutated node, whether anything was removed, and a
    /// local filename the caller may delete from refs when no other
    /// node/subject still references it.
    static func deletingResult(from node: CanvasNode, resultKey: String)
        -> (node: CanvasNode, removed: Bool, orphanFile: String?) {
        var node = node
        var removed = false
        var orphan: String? = nil
        if resultKey == "local" {
            orphan = node.localResultFile
            removed = node.localResultFile != nil
            node.localResultFile = nil
        } else if resultKey == "audio" {
            orphan = node.audioFile
            removed = node.audioFile != nil
            node.audioFile = nil
        } else if resultKey.hasPrefix("history-"),
                  let index = Int(resultKey.dropFirst("history-".count)),
                  node.historyURLs.indices.contains(index) {
            node.historyURLs.remove(at: index)
            removed = true
        } else if let index = Int(resultKey) {
            let urls = node.allResultURLs
            if urls.indices.contains(index) {
                let url = urls[index]
                if node.resultURL == url {
                    node.resultURL = node.resultURLs.first
                    if !node.resultURLs.isEmpty {
                        node.resultURLs.removeFirst()
                    }
                } else {
                    node.resultURLs.removeAll { $0 == url }
                }
                removed = true
            }
        }
        if removed, !node.hasResult {
            // History may remain viewable in assets, but the node
            // itself has no current result and must not claim 已完成.
            node.status = .idle
            node.progress = 0
        }
        return (node, removed, orphan)
    }

    /// True when `file` is still referenced by any node field or
    /// subject card in the given projects (so it must not be
    /// deleted from refs).
    static func fileStillReferenced(_ file: String,
                                    projects: [Project]) -> Bool {
        for project in projects {
            for node in project.nodes {
                if node.localResultFile == file
                    || node.audioFile == file
                    || node.referenceFile == file
                    || node.lastFrameFile == file {
                    return true
                }
            }
            for card in project.subjects
            where card.refFiles.contains(file) {
                return true
            }
        }
        return false
    }
}
