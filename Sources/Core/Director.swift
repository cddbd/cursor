import Foundation
import CoreGraphics

/// Phase 7 3D 导演台 pure model: scene document (templates /
/// characters / props / cameras), editing ops, camera framing math
/// (project characters into a 2D frame for preview + shot list),
/// first-frame prompt generation. Foundation + CoreGraphics only so
/// CI self-tests exercise it; SceneKit rendering lives in
/// UI/DirectorView.swift. The document rides on the canvas node as
/// `directorJSON` (see Models.swift), so old projects decode fine.
///
/// World units are metres. Ground plane is x (right) / z (toward
/// camera), y is up. Character rotation / camera yaw are degrees,
/// 0 = facing -z (away from a camera sitting at +z looking in).

struct DirectorChar: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var x: Double = 0
    var z: Double = 0
    var rotation: Double = 0        // degrees, 0 faces -z
    var color: String = "orange"    // palette key, see DirectorPalette
    var pose: String = "站立"        // 站立 / 坐 / 走 / 挥手

    static let poses = ["站立", "坐", "走", "挥手"]
    private enum CodingKeys: String, CodingKey {
        case id, name, x, z, rotation, color, pose
    }
    /// Standing height used by framing + SceneKit capsule.
    var height: Double { pose == "坐" ? 1.15 : 1.7 }
}

extension DirectorChar {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil ?? UUID()
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil ?? ""
        x = (try? c.decodeIfPresent(Double.self, forKey: .x)) ?? nil ?? 0
        z = (try? c.decodeIfPresent(Double.self, forKey: .z)) ?? nil ?? 0
        rotation = (try? c.decodeIfPresent(Double.self, forKey: .rotation)) ?? nil ?? 0
        color = (try? c.decodeIfPresent(String.self, forKey: .color)) ?? nil ?? "orange"
        pose = (try? c.decodeIfPresent(String.self, forKey: .pose)) ?? nil ?? "站立"
    }
}

struct DirectorProp: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var kind: String                // 桌子 / 椅子 / 沙发 / 柜子 / 灯 / 树 / 车 / 柱子
    var x: Double = 0
    var z: Double = 0
    var rotation: Double = 0
    var scale: Double = 1

    static let kinds = ["桌子", "椅子", "沙发", "柜子", "灯", "树", "车", "柱子"]
    private enum CodingKeys: String, CodingKey {
        case id, kind, x, z, rotation, scale
    }
    /// (width, height, depth) metres at scale 1 — shared by the
    /// SceneKit builder and framing so they never disagree.
    var size: (w: Double, h: Double, d: Double) {
        let base: (Double, Double, Double)
        switch kind {
        case "桌子": base = (1.4, 0.75, 0.8)
        case "椅子": base = (0.5, 0.9, 0.5)
        case "沙发": base = (2.0, 0.9, 0.9)
        case "柜子": base = (1.2, 1.8, 0.5)
        case "灯": base = (0.35, 1.6, 0.35)
        case "树": base = (0.9, 2.6, 0.9)
        case "车": base = (1.8, 1.5, 4.2)
        case "柱子": base = (0.5, 3.0, 0.5)
        default: base = (0.8, 0.8, 0.8)
        }
        let s = max(0.2, min(4, scale))
        return (base.0 * s, base.1 * s, base.2 * s)
    }
}

extension DirectorProp {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil ?? UUID()
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? nil ?? "桌子"
        x = (try? c.decodeIfPresent(Double.self, forKey: .x)) ?? nil ?? 0
        z = (try? c.decodeIfPresent(Double.self, forKey: .z)) ?? nil ?? 0
        rotation = (try? c.decodeIfPresent(Double.self, forKey: .rotation)) ?? nil ?? 0
        scale = (try? c.decodeIfPresent(Double.self, forKey: .scale)) ?? nil ?? 1
    }
}

struct DirectorCamera: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var x: Double = 0
    var y: Double = 1.6
    var z: Double = 6
    var yaw: Double = 0             // degrees; 0 looks toward -z
    var pitch: Double = 0           // degrees; + looks down
    var fov: Double = 55            // vertical field of view, degrees
    var shotType: String = "全景"    // 全景 / 中景 / 近景 / 特写

    static let shotTypes = ["全景", "中景", "近景", "特写"]
    private enum CodingKeys: String, CodingKey {
        case id, name, x, y, z, yaw, pitch, fov, shotType
    }
    /// Suggested distance (m) + height for a shot type, used when the
    /// user switches 景别 so the framing actually changes.
    static func preset(for shotType: String) -> (distance: Double,
                                                 height: Double,
                                                 fov: Double) {
        switch shotType {
        case "特写": return (1.6, 1.6, 40)
        case "近景": return (2.8, 1.6, 45)
        case "中景": return (4.5, 1.6, 50)
        default: return (7.5, 2.2, 55)   // 全景
        }
    }
}

extension DirectorCamera {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil ?? UUID()
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil ?? ""
        x = (try? c.decodeIfPresent(Double.self, forKey: .x)) ?? nil ?? 0
        y = (try? c.decodeIfPresent(Double.self, forKey: .y)) ?? nil ?? 1.6
        z = (try? c.decodeIfPresent(Double.self, forKey: .z)) ?? nil ?? 6
        yaw = (try? c.decodeIfPresent(Double.self, forKey: .yaw)) ?? nil ?? 0
        pitch = (try? c.decodeIfPresent(Double.self, forKey: .pitch)) ?? nil ?? 0
        fov = (try? c.decodeIfPresent(Double.self, forKey: .fov)) ?? nil ?? 55
        shotType = (try? c.decodeIfPresent(String.self, forKey: .shotType)) ?? nil ?? "全景"
    }
}

struct DirectorScene: Codable, Equatable {
    var template: String = "客厅"
    var characters: [DirectorChar] = []
    var props: [DirectorProp] = []
    var cameras: [DirectorCamera] = []
    var duration: Double = 6        // seconds, for the shot list

    static let templates = ["客厅", "办公室", "街道", "教室",
                            "咖啡馆", "舞台", "空场"]
    private enum CodingKeys: String, CodingKey {
        case template, characters, props, cameras, duration
    }

    /// Starter set dressing per template (props + floor/wall colors
    /// are derived in DirectorPalette). Characters/cameras survive a
    /// template switch; only props are re-dressed.
    static func defaultProps(for template: String) -> [DirectorProp] {
        func p(_ kind: String, _ x: Double, _ z: Double,
               _ r: Double = 0) -> DirectorProp {
            DirectorProp(kind: kind, x: x, z: z, rotation: r)
        }
        switch template {
        case "客厅":
            return [p("沙发", 0, -2.2), p("桌子", 0, -0.9),
                    p("柜子", -3.2, -2.6), p("灯", 2.8, -2.4)]
        case "办公室":
            return [p("桌子", -1.4, -1.6), p("桌子", 1.4, -1.6),
                    p("椅子", -1.4, -0.6, 180), p("椅子", 1.4, -0.6, 180),
                    p("柜子", 3.4, -2.6)]
        case "街道":
            return [p("车", -2.6, -3.2, 90), p("树", 3.0, -2.0),
                    p("树", -3.4, 0.5), p("灯", 3.2, 1.2)]
        case "教室":
            return [p("桌子", 0, -3.0), p("椅子", -1.6, -0.8, 180),
                    p("椅子", 0, -0.8, 180), p("椅子", 1.6, -0.8, 180),
                    p("柜子", -3.6, -3.0)]
        case "咖啡馆":
            return [p("桌子", -1.8, -1.2), p("桌子", 1.8, -1.2),
                    p("椅子", -1.8, -0.2, 180), p("椅子", 1.8, -0.2, 180),
                    p("沙发", 0, -3.0)]
        case "舞台":
            return [p("柱子", -3.2, -3.0), p("柱子", 3.2, -3.0),
                    p("灯", -2.2, 1.5), p("灯", 2.2, 1.5)]
        default:   // 空场
            return []
        }
    }

    /// A fresh scene: template dressing + named characters lined up
    /// facing the default camera + 全景/中景 two cameras.
    static func make(template: String,
                     characterNames: [String]) -> DirectorScene {
        let name = templates.contains(template) ? template : "客厅"
        let names = characterNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let palette = DirectorPalette.characterColors
        var chars: [DirectorChar] = []
        for (i, charName) in (names.isEmpty ? ["角色1"] : names)
            .enumerated() {
            let offset = Double(i) - Double(max(0, names.count - 1)) / 2
            chars.append(DirectorChar(
                name: charName, x: offset * 1.6, z: -0.5,
                rotation: 180,
                color: palette[i % palette.count]))
        }
        return DirectorScene(
            template: name,
            characters: chars,
            props: defaultProps(for: name),
            cameras: [
                DirectorCamera(name: "机位1 全景", x: 0, y: 2.2, z: 7,
                               shotType: "全景"),
                DirectorCamera(name: "机位2 中景", x: 2.6, y: 1.6,
                               z: 4.2, yaw: 28, shotType: "中景"),
            ],
            duration: 6)
    }

    // MARK: JSON (node.directorJSON)

    func jsonString() -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        guard let data = try? enc.encode(sanitized()),
              let text = String(data: data, encoding: .utf8)
        else { return "" }
        return text
    }

    /// Tolerant decode: empty/garbage -> a fresh 客厅 scene, never a
    /// crash and never an empty void the UI cannot render.
    static func from(json: String) -> DirectorScene {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, let data = trimmed.data(using: .utf8),
           let scene = try? JSONDecoder().decode(
               DirectorScene.self, from: data) {
            return scene.sanitized()
        }
        return make(template: "客厅", characterNames: [])
    }

    /// Clamp every numeric field into sane ranges (hand-edited or
    /// model-written JSON must not put a camera at x=1e9).
    func sanitized() -> DirectorScene {
        var out = self
        // Caps: a hand-edited scene with thousands of nodes would
        // hang SceneKit rebuilds on every slider tick.
        out.characters = Array(out.characters.prefix(24))
        out.props = Array(out.props.prefix(60))
        out.cameras = Array(out.cameras.prefix(12))
        var seenIDs = Set<UUID>()
        for i in out.characters.indices {
            if seenIDs.contains(out.characters[i].id) {
                out.characters[i].id = UUID()
            }
            seenIDs.insert(out.characters[i].id)
            if DirectorPalette.characterHex[out.characters[i].color] == nil {
                out.characters[i].color = "orange"
            }
            out.characters[i].name = out.characters[i].name
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for i in out.props.indices {
            if seenIDs.contains(out.props[i].id) {
                out.props[i].id = UUID()
            }
            seenIDs.insert(out.props[i].id)
            if !DirectorProp.kinds.contains(out.props[i].kind) {
                out.props[i].kind = "桌子"
            }
        }
        for i in out.cameras.indices {
            if seenIDs.contains(out.cameras[i].id) {
                out.cameras[i].id = UUID()
            }
            seenIDs.insert(out.cameras[i].id)
            out.cameras[i].name = out.cameras[i].name
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !Self.templates.contains(out.template) { out.template = "客厅" }
        out.duration = min(45, max(1, out.duration.isFinite
                                   ? out.duration : 6))
        func clampPos(_ v: Double) -> Double {
            v.isFinite ? min(30, max(-30, v)) : 0
        }
        for i in out.characters.indices {
            out.characters[i].x = clampPos(out.characters[i].x)
            out.characters[i].z = clampPos(out.characters[i].z)
            out.characters[i].rotation =
                DirectorOps.normalizedAngle(out.characters[i].rotation)
            if !DirectorChar.poses.contains(out.characters[i].pose) {
                out.characters[i].pose = "站立"
            }
            if out.characters[i].name.isEmpty {
                out.characters[i].name = "角色\(i + 1)"
            }
        }
        for i in out.props.indices {
            out.props[i].x = clampPos(out.props[i].x)
            out.props[i].z = clampPos(out.props[i].z)
            out.props[i].rotation =
                DirectorOps.normalizedAngle(out.props[i].rotation)
            out.props[i].scale = out.props[i].scale.isFinite
                ? min(4, max(0.2, out.props[i].scale)) : 1
        }
        for i in out.cameras.indices {
            out.cameras[i].x = clampPos(out.cameras[i].x)
            out.cameras[i].z = clampPos(out.cameras[i].z)
            out.cameras[i].y = out.cameras[i].y.isFinite
                ? min(15, max(0.2, out.cameras[i].y)) : 1.6
            out.cameras[i].yaw =
                DirectorOps.normalizedAngle(out.cameras[i].yaw)
            out.cameras[i].pitch = out.cameras[i].pitch.isFinite
                ? min(80, max(-80, out.cameras[i].pitch)) : 0
            out.cameras[i].fov = out.cameras[i].fov.isFinite
                ? min(100, max(20, out.cameras[i].fov)) : 55
            if !DirectorCamera.shotTypes.contains(
                out.cameras[i].shotType) {
                out.cameras[i].shotType = "全景"
            }
            if out.cameras[i].name.isEmpty {
                out.cameras[i].name = "机位\(i + 1)"
            }
        }
        if out.cameras.isEmpty {
            out.cameras = [DirectorCamera(name: "机位1 全景", z: 7)]
        }
        return out
    }

    var summary: String {
        "\(template) · \(characters.count) 角色 · \(props.count) 道具"
            + " · \(cameras.count) 机位 · \(Int(duration))秒"
    }
}

extension DirectorScene {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        template = (try? c.decodeIfPresent(String.self, forKey: .template)) ?? nil ?? "客厅"
        characters = (try? c.decodeIfPresent([DirectorChar].self, forKey: .characters)) ?? nil ?? []
        props = (try? c.decodeIfPresent([DirectorProp].self, forKey: .props)) ?? nil ?? []
        cameras = (try? c.decodeIfPresent([DirectorCamera].self, forKey: .cameras)) ?? nil ?? []
        duration = (try? c.decodeIfPresent(Double.self, forKey: .duration)) ?? nil ?? 6
    }
}

/// Colors as hex strings so the pure model carries no UIKit.
/// DirectorView converts; tests just check the keys exist.
enum DirectorPalette {
    static let characterColors = ["orange", "blue", "green", "pink",
                                  "purple", "yellow", "teal", "red"]
    static let characterHex: [String: String] = [
        "orange": "#E86C36", "blue": "#3B82F6", "green": "#22C55E",
        "pink": "#EC4899", "purple": "#A855F7", "yellow": "#EAB308",
        "teal": "#14B8A6", "red": "#EF4444",
    ]
    /// (floor, wall) per template.
    static func stageHex(for template: String) -> (floor: String,
                                                   wall: String) {
        switch template {
        case "办公室": return ("#4B5563", "#9CA3AF")
        case "街道": return ("#374151", "#6B7280")
        case "教室": return ("#92600F", "#D6C7A8")
        case "咖啡馆": return ("#6B4226", "#C9A227")
        case "舞台": return ("#1F2937", "#7C2D12")
        case "空场": return ("#2A2A2E", "#3A3A40")
        default: return ("#7A5C3E", "#B8A88F")   // 客厅
        }
    }
    static func propHex(for kind: String) -> String {
        switch kind {
        case "桌子": return "#8B5E34"
        case "椅子": return "#5B7C99"
        case "沙发": return "#7C4A5A"
        case "柜子": return "#6B4F2E"
        case "灯": return "#F5C542"
        case "树": return "#2E7D32"
        case "车": return "#455A64"
        case "柱子": return "#9E9E9E"
        default: return "#8D8D93"
        }
    }
}

// MARK: - Editing ops (pure: scene in, scene out)

enum DirectorOps {
    static func normalizedAngle(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0 }
        var a = degrees.truncatingRemainder(dividingBy: 360)
        if a > 180 { a -= 360 }
        if a <= -180 { a += 360 }
        return a
    }

    static func applyingTemplate(_ scene: DirectorScene,
                                 template: String) -> DirectorScene {
        guard DirectorScene.templates.contains(template) else {
            return scene.sanitized()
        }
        var out = scene
        out.template = template
        out.props = DirectorScene.defaultProps(for: out.template)
        return out.sanitized()
    }

    static func addingCharacter(_ scene: DirectorScene,
                                name: String) -> DirectorScene {
        var out = scene
        let palette = DirectorPalette.characterColors
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        out.characters.append(DirectorChar(
            name: trimmed.isEmpty
                ? "角色\(out.characters.count + 1)" : trimmed,
            x: Double(out.characters.count % 5 - 2) * 1.4, z: -0.5,
            rotation: 180,
            color: palette[out.characters.count % palette.count]))
        return out.sanitized()
    }

    static func removingCharacter(_ scene: DirectorScene,
                                  id: UUID) -> DirectorScene {
        var out = scene
        out.characters.removeAll { $0.id == id }
        return out
    }

    static func movingCharacter(_ scene: DirectorScene, id: UUID,
                                x: Double, z: Double) -> DirectorScene {
        var out = scene
        if let i = out.characters.firstIndex(where: { $0.id == id }) {
            out.characters[i].x = x
            out.characters[i].z = z
        }
        return out.sanitized()
    }

    static func rotatingCharacter(_ scene: DirectorScene, id: UUID,
                                  degrees: Double) -> DirectorScene {
        var out = scene
        if let i = out.characters.firstIndex(where: { $0.id == id }) {
            out.characters[i].rotation = normalizedAngle(
                out.characters[i].rotation + degrees)
        }
        return out
    }

    static func addingProp(_ scene: DirectorScene,
                           kind: String) -> DirectorScene {
        var out = scene
        out.props.append(DirectorProp(
            kind: DirectorProp.kinds.contains(kind) ? kind : "桌子",
            x: Double(out.props.count % 5 - 2) * 1.2, z: -1.8))
        return out.sanitized()
    }

    static func removingProp(_ scene: DirectorScene,
                             id: UUID) -> DirectorScene {
        var out = scene
        out.props.removeAll { $0.id == id }
        return out
    }

    static func movingProp(_ scene: DirectorScene, id: UUID,
                           x: Double, z: Double) -> DirectorScene {
        var out = scene
        if let i = out.props.firstIndex(where: { $0.id == id }) {
            out.props[i].x = x
            out.props[i].z = z
        }
        return out.sanitized()
    }

    static func addingCamera(_ scene: DirectorScene,
                             shotType: String) -> DirectorScene {
        var out = scene
        let type = DirectorCamera.shotTypes.contains(shotType)
            ? shotType : "全景"
        let preset = DirectorCamera.preset(for: type)
        out.cameras.append(DirectorCamera(
            name: "机位\(out.cameras.count + 1) \(type)",
            x: 0, y: preset.height, z: preset.distance - 0.5,
            fov: preset.fov, shotType: type))
        return out.sanitized()
    }

    static func removingCamera(_ scene: DirectorScene,
                               id: UUID) -> DirectorScene {
        var out = scene
        // Always keep at least one camera to look through.
        guard out.cameras.count > 1 else { return out }
        out.cameras.removeAll { $0.id == id }
        return out.sanitized()
    }

    /// Switch a camera's 景别: keep its direction to the stage
    /// centre, move it to the preset distance/height/fov.
    static func applyingShotType(_ scene: DirectorScene, cameraID: UUID,
                                 shotType: String) -> DirectorScene {
        var out = scene
        guard DirectorCamera.shotTypes.contains(shotType),
              let i = out.cameras.firstIndex(where: { $0.id == cameraID })
        else { return out.sanitized() }
        let preset = DirectorCamera.preset(for: shotType)
        let cam = out.cameras[i]
        let length = max(0.001, (cam.x * cam.x + cam.z * cam.z).squareRoot())
        out.cameras[i].x = cam.x / length * preset.distance
        out.cameras[i].z = cam.z / length * preset.distance
        out.cameras[i].y = preset.height
        out.cameras[i].fov = preset.fov
        out.cameras[i].shotType = shotType
        out.cameras[i].yaw = normalizedAngle(
            atan2(cam.x, cam.z) * 180 / Double.pi)
        return out.sanitized()
    }
}

// MARK: - Camera framing math

/// Where one character lands in a camera's frame. Rect is in
/// normalized frame coordinates (0...1, origin top-left); it may
/// extend past the edges when the character is partly out of frame.
struct DirectorFraming: Equatable {
    var characterID: UUID
    var name: String
    var rect: CGRect
    var depth: Double          // metres in front of the camera
    var inFrame: Bool
    var facingCamera: Bool
    /// 左 / 中 / 右 third of the frame the character centre sits in.
    var horizontalThird: String {
        let cx = Double(rect.midX)
        if cx < 1.0 / 3.0 { return "画面左侧" }
        if cx > 2.0 / 3.0 { return "画面右侧" }
        return "画面中央"
    }
}

enum DirectorFramingMath {
    /// Pinhole projection. Camera looks along yaw (0 = -z) with
    /// pitch down; aspect is width/height of the target frame.
    static func frame(scene: DirectorScene, camera: DirectorCamera,
                      aspect: Double = 9.0 / 16.0) -> [DirectorFraming] {
        let yaw = camera.yaw * Double.pi / 180
        let pitch = camera.pitch * Double.pi / 180
        // Forward / right / up basis (right-handed, y up).
        let forward = (x: -sin(yaw) * cos(pitch),
                       y: -sin(pitch),
                       z: -cos(yaw) * cos(pitch))
        let right = (x: cos(yaw), y: 0.0, z: -sin(yaw))
        let up = (x: -sin(yaw) * sin(pitch),
                  y: cos(pitch),
                  z: -cos(yaw) * sin(pitch))
        let tanV = tan(camera.fov * Double.pi / 360)
        let tanH = tanV * max(0.1, aspect)

        func project(x: Double, y: Double, z: Double)
            -> (u: Double, v: Double, depth: Double)? {
            let dx = x - camera.x, dy = y - camera.y, dz = z - camera.z
            let depth = dx * forward.x + dy * forward.y + dz * forward.z
            guard depth > 0.1 else { return nil }
            let side = dx * right.x + dy * right.y + dz * right.z
            let rise = dx * up.x + dy * up.y + dz * up.z
            return (u: 0.5 + (side / depth) / (2 * tanH),
                    v: 0.5 - (rise / depth) / (2 * tanV),
                    depth: depth)
        }

        return scene.characters.compactMap { char in
            guard let feet = project(x: char.x, y: 0, z: char.z),
                  let head = project(x: char.x, y: char.height, z: char.z)
            else { return nil }
            // Character width ~0.45m at that depth.
            let halfWidth = (0.225 / feet.depth) / (2 * tanH)
            let rect = CGRect(
                x: feet.u - halfWidth, y: head.v,
                width: halfWidth * 2,
                height: max(0.01, feet.v - head.v))
            let inFrame = rect.intersects(
                CGRect(x: 0, y: 0, width: 1, height: 1))
            // Facing: character forward vs direction to camera.
            let charYaw = char.rotation * Double.pi / 180
            let charForward = (x: -sin(charYaw), z: -cos(charYaw))
            let toCam = (x: camera.x - char.x, z: camera.z - char.z)
            let toCamLen = max(0.001, (toCam.x * toCam.x
                                       + toCam.z * toCam.z).squareRoot())
            let facing = (charForward.x * toCam.x
                          + charForward.z * toCam.z) / toCamLen > 0.3
            return DirectorFraming(
                characterID: char.id, name: char.name, rect: rect,
                depth: feet.depth, inFrame: inFrame,
                facingCamera: facing)
        }
    }

    /// Characters actually visible, nearest first.
    static func visible(scene: DirectorScene, camera: DirectorCamera,
                        aspect: Double = 9.0 / 16.0) -> [DirectorFraming] {
        frame(scene: scene, camera: camera, aspect: aspect)
            .filter { $0.inFrame }
            .sorted { $0.depth < $1.depth }
    }
}

// MARK: - Text exports (shot list + first-frame prompt)

enum DirectorExport {
    /// One line per camera: 景别 / 机位 / 入画角色 / 时长.
    static func shotListText(scene: DirectorScene) -> String {
        var lines = ["导演台分镜 · \(scene.template) · 共 \(scene.cameras.count) 机位"]
        for (i, cam) in scene.cameras.enumerated() {
            let visible = DirectorFramingMath.visible(
                scene: scene, camera: cam)
            let who = visible.isEmpty
                ? "（无角色入画，空镜）"
                : visible.map {
                    "\($0.name)在\($0.horizontalThird)"
                        + ($0.facingCamera ? "，面向镜头" : "，背对/侧对镜头")
                  }.joined(separator: "；")
            lines.append(
                "镜头\(i + 1)「\(cam.name)」\(cam.shotType)：\(who)，"
                + "时长 \(Int(scene.duration)) 秒")
        }
        return lines.joined(separator: "\n")
    }

    /// Image-generation prompt for this camera's first frame, built
    /// from template + visible characters (pose/position) + props.
    /// This is the 两步法精修首帧 input: snapshot for layout, prompt
    /// for the actual generation.
    static func firstFramePrompt(scene: DirectorScene,
                                 camera: DirectorCamera,
                                 aspectRatio: String = "9:16") -> String {
        let visible = DirectorFramingMath.visible(
            scene: scene, camera: camera)
        var parts: [String] = []
        parts.append("\(scene.template)场景，\(camera.shotType)构图")
        if visible.isEmpty {
            parts.append("空镜，无人物")
        } else {
            for item in visible {
                let pose = scene.characters
                    .first(where: { $0.id == item.characterID })?.pose
                    ?? "站立"
                parts.append(
                    "\(item.name)\(pose)在\(item.horizontalThird)"
                    + (item.facingCamera ? "，面向镜头" : "，侧对镜头"))
            }
        }
        let propNames = Array(Set(scene.props.map { $0.kind })).sorted()
        if !propNames.isEmpty {
            parts.append("场景陈设：\(propNames.joined(separator: "、"))")
        }
        let orientation: String
        switch aspectRatio {
        case "16:9", "21:9", "3:2", "4:3", "5:4":
            orientation = "横版构图"
        case "1:1":
            orientation = "方形构图"
        default:
            orientation = "竖版构图"
        }
        parts.append("电影感布光，人物站位与参考图一致，\(orientation)（\(aspectRatio)）")
        return parts.joined(separator: "，")
    }
}
