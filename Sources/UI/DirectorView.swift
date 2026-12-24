import SwiftUI
import SceneKit
import UIKit

/// Phase 7 3D 导演台: SceneKit stage (template set dressing,
/// capsule characters with poses, box/cylinder props, switchable
/// cameras + free orbit), character/prop/camera editing, and the
/// exports that close the loop back to generation: camera snapshot
/// -> 首帧参考 image node, first-frame prompt -> image node,
/// multi-camera snapshot row, shot-list text. The scene document
/// is DirectorScene (Core/Director.swift) stored on the node.
struct DirectorView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    var projectID: UUID
    var nodeID: UUID

    @State private var scene: DirectorScene
    @State private var selectedCameraID: UUID?
    @State private var freeView = false
    @State private var notice: String? = nil
    @State private var newCharacterName = ""
    @StateObject private var renderer = DirectorRenderer()

    init(projectID: UUID, nodeID: UUID, initialJSON: String) {
        self.projectID = projectID
        self.nodeID = nodeID
        let loaded = DirectorScene.from(json: initialJSON)
        _scene = State(initialValue: loaded)
        _selectedCameraID = State(
            initialValue: loaded.cameras.first?.id)
    }

    private var node: CanvasNode? {
        store.node(projectID: projectID, nodeID: nodeID)
    }
    private var selectedCamera: DirectorCamera? {
        scene.cameras.first(where: { $0.id == selectedCameraID })
            ?? scene.cameras.first
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    stage
                    cameraBar
                    if let notice {
                        Text(notice).font(.subheadline)
                            .foregroundColor(Theme.accent)
                    }
                    templateSection
                    charactersSection
                    propsSection
                    camerasSection
                    exportSection
                }
                .padding(16)
                .padding(.bottom, 32)
            }
            .background(Theme.bg)
            .navigationTitle("导演台 · \(node?.title ?? "")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { save(); dismiss() }
                }
            }
            .keyboardDoneToolbar()
        }
        .preferredColorScheme(.dark)
    }

    // MARK: Stage

    private var stage: some View {
        VStack(spacing: 8) {
            DirectorSceneView(scene: scene,
                              selectedCameraID: selectedCamera?.id,
                              freeView: freeView,
                              renderer: renderer)
                .frame(height: 360)
                .cornerRadius(16)
                .overlay(RoundedRectangle(cornerRadius: 16)
                    .stroke(Theme.cardBorder, lineWidth: 1))
            HStack {
                Text(freeView
                     ? "自由视角：拖动旋转、双指缩放看片场"
                     : "机位预览：\(selectedCamera?.name ?? "")"
                        + "（\(selectedCamera?.shotType ?? "")）")
                    .font(.caption).foregroundColor(Theme.muted)
                Spacer()
                Toggle("自由视角", isOn: $freeView)
                    .font(.caption).fixedSize()
                    .tint(Theme.accent)
            }
            if let camera = selectedCamera, !freeView {
                let visible = DirectorFramingMath.visible(
                    scene: scene, camera: camera)
                Text(visible.isEmpty
                     ? "当前机位无角色入画（空镜）"
                     : "入画：" + visible.map {
                         "\($0.name)·\($0.horizontalThird)"
                       }.joined(separator: "，"))
                    .font(.caption).foregroundColor(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var cameraBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(scene.cameras) { camera in
                    Button {
                        selectedCameraID = camera.id
                        freeView = false
                    } label: {
                        Label("\(camera.name)",
                              systemImage: "video")
                            .font(.subheadline)
                            .fontWeight(selectedCamera?.id == camera.id
                                        && !freeView
                                        ? .semibold : .regular)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(selectedCamera?.id == camera.id
                                        && !freeView
                                        ? Theme.accent : Theme.card)
                            .foregroundColor(.white)
                            .cornerRadius(999)
                    }
                }
            }
        }
    }

    // MARK: Sections

    private var templateSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("片场模板").font(.headline).foregroundColor(.white)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(DirectorScene.templates, id: \.self) { name in
                        Button {
                            update(DirectorOps.applyingTemplate(
                                scene, template: name))
                            notice = "已换成\(name)片场（道具重新布置，"
                                + "角色和机位保留）"
                        } label: {
                            Text(name).font(.subheadline)
                                .fontWeight(scene.template == name
                                            ? .semibold : .regular)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(scene.template == name
                                            ? Theme.accent : Theme.card)
                                .foregroundColor(.white)
                                .cornerRadius(999)
                        }
                    }
                }
            }
            Stepper("镜头时长 \(Int(scene.duration)) 秒",
                    value: Binding(
                        get: { scene.duration },
                        set: { value in
                            var next = scene
                            next.duration = value
                            update(next)
                        }), in: 2...45, step: 1)
                .foregroundColor(.white)
        }
        .padding(14).background(Theme.card).cornerRadius(16)
    }

    private var charactersSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("角色（\(scene.characters.count)）")
                .font(.headline).foregroundColor(.white)
            ForEach(scene.characters) { char in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(Color(uiColor: UIColor(
                                hex: DirectorPalette.characterHex[
                                    char.color] ?? "#E86C36")))
                            .frame(width: 14, height: 14)
                        TextField("角色名", text: charNameBinding(char.id))
                            .fontWeight(.semibold).foregroundColor(.white)
                        Picker("姿态", selection: charPoseBinding(char.id)) {
                            ForEach(DirectorChar.poses, id: \.self) {
                                Text($0).tag($0)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 190)
                        Button(role: .destructive) {
                            update(DirectorOps.removingCharacter(
                                scene, id: char.id))
                        } label: {
                            Image(systemName: "trash")
                        }
                    }
                    sliderRow("左右", value: charBinding(char.id, \.x),
                              range: -10...10)
                    sliderRow("前后", value: charBinding(char.id, \.z),
                              range: -8...8)
                    sliderRow("朝向", value: charBinding(char.id, \.rotation),
                              range: -180...180)
                }
                .padding(10)
                .background(Color.white.opacity(0.04)).cornerRadius(12)
            }
            HStack(spacing: 8) {
                TextField("新角色名", text: $newCharacterName)
                    .foregroundColor(.white)
                    .padding(10).background(Color.white.opacity(0.06))
                    .cornerRadius(10)
                Button {
                    update(DirectorOps.addingCharacter(
                        scene, name: newCharacterName))
                    newCharacterName = ""
                } label: {
                    Label("加角色", systemImage: "person.badge.plus")
                        .fontWeight(.semibold)
                }
                .foregroundColor(Theme.accent)
            }
        }
        .padding(14).background(Theme.card).cornerRadius(16)
    }

    private var propsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("道具（\(scene.props.count)）")
                    .font(.headline).foregroundColor(.white)
                Spacer()
                Menu {
                    ForEach(DirectorProp.kinds, id: \.self) { kind in
                        Button(kind) {
                            update(DirectorOps.addingProp(
                                scene, kind: kind))
                        }
                    }
                } label: {
                    Label("加道具", systemImage: "plus.circle")
                        .foregroundColor(Theme.accent)
                }
            }
            ForEach(scene.props) { prop in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(prop.kind).fontWeight(.semibold)
                            .foregroundColor(.white)
                        Spacer()
                        Button(role: .destructive) {
                            update(DirectorOps.removingProp(
                                scene, id: prop.id))
                        } label: {
                            Image(systemName: "trash")
                        }
                    }
                    sliderRow("左右", value: propBinding(prop.id, \.x),
                              range: -6...6)
                    sliderRow("前后", value: propBinding(prop.id, \.z),
                              range: -5...5)
                    sliderRow("朝向",
                              value: propBinding(prop.id, \.rotation),
                              range: -180...180)
                    sliderRow("大小", value: propBinding(prop.id, \.scale),
                              range: 0.3...2.5)
                }
                .padding(10)
                .background(Color.white.opacity(0.04)).cornerRadius(12)
            }
        }
        .padding(14).background(Theme.card).cornerRadius(16)
    }

    private var camerasSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("机位（\(scene.cameras.count)）")
                    .font(.headline).foregroundColor(.white)
                Spacer()
                Menu {
                    ForEach(DirectorCamera.shotTypes, id: \.self) { type in
                        Button("加\(type)机位") {
                            update(DirectorOps.addingCamera(
                                scene, shotType: type))
                            selectedCameraID = scene.cameras.last?.id
                        }
                    }
                } label: {
                    Label("加机位", systemImage: "video.badge.plus")
                        .foregroundColor(Theme.accent)
                }
            }
            ForEach(scene.cameras) { camera in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            selectedCameraID = camera.id
                            freeView = false
                        } label: {
                            Label(camera.name, systemImage: "video")
                                .fontWeight(selectedCamera?.id == camera.id
                                            ? .semibold : .regular)
                                .foregroundColor(
                                    selectedCamera?.id == camera.id
                                        ? Theme.accent : .white)
                        }
                        Spacer()
                        Picker("景别", selection: Binding(
                            get: { camera.shotType },
                            set: { type in
                                update(DirectorOps.applyingShotType(
                                    scene, cameraID: camera.id,
                                    shotType: type))
                                selectedCameraID = camera.id
                                freeView = false
                            })) {
                            ForEach(DirectorCamera.shotTypes, id: \.self) {
                                Text($0).tag($0)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 210)
                        if scene.cameras.count > 1 {
                            Button(role: .destructive) {
                                update(DirectorOps.removingCamera(
                                    scene, id: camera.id))
                            } label: {
                                Image(systemName: "trash")
                            }
                        }
                    }
                    sliderRow("左右", value: camBinding(camera.id, \.x),
                              range: -8...8)
                    sliderRow("高度", value: camBinding(camera.id, \.y),
                              range: 0.3...6)
                    sliderRow("前后", value: camBinding(camera.id, \.z),
                              range: -4...10)
                    sliderRow("摇镜", value: camBinding(camera.id, \.yaw),
                              range: -180...180)
                    sliderRow("俯仰", value: camBinding(camera.id, \.pitch),
                              range: -40...60)
                    sliderRow("视角", value: camBinding(camera.id, \.fov),
                              range: 25...90)
                }
                .padding(10)
                .background(Color.white.opacity(0.04)).cornerRadius(12)
            }
        }
        .padding(14).background(Theme.card).cornerRadius(16)
    }

    private var exportSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("导出").font(.headline).foregroundColor(.white)
            PrimaryButton(title: "导出当前机位首帧参考图",
                          icon: "camera.viewfinder") {
                exportSnapshot(camera: selectedCamera)
            }
            Button {
                exportPromptNode(camera: selectedCamera)
            } label: {
                Label("生成首帧提示词节点（当前机位）",
                      systemImage: "text.badge.plus")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(Color.white.opacity(0.08))
                    .foregroundColor(.white).cornerRadius(14)
            }
            Button {
                exportAllCameras()
            } label: {
                Label("多镜导出：全部机位各一张参考图",
                      systemImage: "square.stack.3d.up")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(Color.white.opacity(0.08))
                    .foregroundColor(.white).cornerRadius(14)
            }
            Button {
                UIPasteboard.general.string =
                    DirectorExport.shotListText(scene: scene)
                notice = "分镜表已复制（\(scene.cameras.count) 个机位）"
            } label: {
                Label("复制分镜表", systemImage: "doc.on.doc")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(Color.white.opacity(0.08))
                    .foregroundColor(.white).cornerRadius(14)
            }
            Text("参考图是白模站位图：连到图片/视频节点作参考，"
                 + "配合首帧提示词生成正式画面（两步法）。")
                .font(.caption).foregroundColor(Theme.muted)
        }
        .padding(14).background(Theme.card).cornerRadius(16)
    }

    // MARK: Bindings + persistence

    private func sliderRow(_ label: String, value: Binding<Double>,
                           range: ClosedRange<Double>) -> some View {
        HStack(spacing: 10) {
            Text(label).font(.caption).foregroundColor(Theme.muted)
                .frame(width: 34, alignment: .leading)
            Slider(value: value, in: range).tint(Theme.accent)
            Text(String(format: "%.1f", value.wrappedValue))
                .font(.caption).monospacedDigit()
                .foregroundColor(Theme.muted)
                .frame(width: 38, alignment: .trailing)
        }
    }

    private func charBinding(
        _ id: UUID,
        _ keyPath: WritableKeyPath<DirectorChar, Double>)
        -> Binding<Double> {
        Binding(
            get: {
                scene.characters.first(where: { $0.id == id })?[keyPath: keyPath] ?? 0
            },
            set: { value in
                var next = scene
                if let i = next.characters.firstIndex(
                    where: { $0.id == id }) {
                    next.characters[i][keyPath: keyPath] = value
                }
                update(next)
            })
    }
    private func charNameBinding(_ id: UUID) -> Binding<String> {
        Binding(
            get: {
                scene.characters.first(where: { $0.id == id })?.name ?? ""
            },
            set: { value in
                var next = scene
                if let i = next.characters.firstIndex(
                    where: { $0.id == id }) {
                    next.characters[i].name = value
                }
                update(next)
            })
    }
    private func charPoseBinding(_ id: UUID) -> Binding<String> {
        Binding(
            get: {
                scene.characters.first(where: { $0.id == id })?.pose
                    ?? "站立"
            },
            set: { value in
                var next = scene
                if let i = next.characters.firstIndex(
                    where: { $0.id == id }) {
                    next.characters[i].pose = value
                }
                update(next)
            })
    }
    private func propBinding(
        _ id: UUID,
        _ keyPath: WritableKeyPath<DirectorProp, Double>)
        -> Binding<Double> {
        Binding(
            get: {
                scene.props.first(where: { $0.id == id })?[keyPath: keyPath] ?? 0
            },
            set: { value in
                var next = scene
                if let i = next.props.firstIndex(where: { $0.id == id }) {
                    next.props[i][keyPath: keyPath] = value
                }
                update(next)
            })
    }
    private func camBinding(
        _ id: UUID,
        _ keyPath: WritableKeyPath<DirectorCamera, Double>)
        -> Binding<Double> {
        Binding(
            get: {
                scene.cameras.first(where: { $0.id == id })?[keyPath: keyPath] ?? 0
            },
            set: { value in
                var next = scene
                if let i = next.cameras.firstIndex(
                    where: { $0.id == id }) {
                    next.cameras[i][keyPath: keyPath] = value
                }
                update(next)
            })
    }

    private func update(_ next: DirectorScene) {
        scene = next.sanitized()
        if selectedCameraID == nil
            || !scene.cameras.contains(where: {
                $0.id == selectedCameraID
            }) {
            selectedCameraID = scene.cameras.first?.id
        }
        save()
    }

    private func save() {
        let json = scene.jsonString()
        let shotList = DirectorExport.shotListText(scene: scene)
        store.updateNode(projectID: projectID, nodeID: nodeID) {
            $0.directorJSON = json
            // Only seed an empty prompt; never overwrite the
            // user's own node prompt on every slider tick.
            if $0.prompt.trimmingCharacters(
                in: .whitespacesAndNewlines).isEmpty {
                $0.prompt = shotList
            }
        }
    }

    // MARK: Exports

    private var projectAspect: String {
        store.project(id: projectID)?.aspectRatio ?? node?.aspectRatio
            ?? "9:16"
    }

    /// Center-crop a stage snapshot to the project画幅 so the
    /// first-frame reference matches the generation aspect.
    private func croppedToAspect(_ image: UIImage) -> UIImage {
        let parts = projectAspect.split(separator: ":")
            .compactMap { Double($0) }
        guard parts.count == 2, parts[0] > 0, parts[1] > 0,
              let cg = image.cgImage else { return image }
        let target = parts[0] / parts[1]
        let w = Double(cg.width), h = Double(cg.height)
        let cropW = min(w, h * target)
        let cropH = min(h, w / target)
        let rect = CGRect(x: (w - cropW) / 2, y: (h - cropH) / 2,
                          width: cropW, height: cropH)
        guard let cropped = cg.cropping(to: rect) else { return image }
        return UIImage(cgImage: cropped, scale: image.scale,
                       orientation: image.imageOrientation)
    }

    private func exportSnapshot(camera: DirectorCamera?) {
        guard let camera else { return }
        guard let node else {
            notice = "导演台节点已被删除，导出不了"
            return
        }
        guard let raw = renderer.snapshot(cameraID: camera.id),
              let file = MediaProcessing.saveImage(
                  croppedToAspect(raw), refsDir: store.refsDir,
                  prefix: "director")
        else {
            notice = "截图失败：等片场渲染出来再试"
            return
        }
        store.addMediaNode(
            projectID: projectID, kind: .image,
            title: "\(camera.name) 首帧参考",
            prompt: DirectorExport.firstFramePrompt(
                scene: scene, camera: camera,
                aspectRatio: projectAspect),
            file: file, near: node, connectFrom: nodeID)
        notice = "已导出「\(camera.name)」首帧参考图节点（连在导演台后面）"
    }

    private func exportPromptNode(camera: DirectorCamera?) {
        guard let camera else { return }
        guard let node else {
            notice = "导演台节点已被删除，导出不了"
            return
        }
        let prompt = DirectorExport.firstFramePrompt(
            scene: scene, camera: camera, aspectRatio: projectAspect)
        let imageNode = CanvasNode(
            kind: .image, title: "\(camera.name) 首帧",
            prompt: prompt, x: node.x + 280, y: node.y,
            aspectRatio: projectAspect)
        store.mutateProject(id: projectID) { project in
            project.nodes.append(imageNode)
            project.connections.append(
                Connection(from: nodeID, to: imageNode.id))
        }
        notice = "已建首帧图片节点，提示词按当前机位站位写好"
    }

    private func exportAllCameras() {
        guard let node else {
            notice = "导演台节点已被删除，导出不了"
            return
        }
        var made = 0
        for (index, camera) in scene.cameras.enumerated() {
            guard let raw = renderer.snapshot(cameraID: camera.id),
                  let file = MediaProcessing.saveImage(
                      croppedToAspect(raw), refsDir: store.refsDir,
                      prefix: "director")
            else { continue }
            store.addMediaNode(
                projectID: projectID, kind: .image,
                title: "\(camera.name) 首帧参考",
                prompt: DirectorExport.firstFramePrompt(
                    scene: scene, camera: camera,
                    aspectRatio: projectAspect),
                file: file, near: node, connectFrom: nodeID,
                offsetIndex: index)
            made += 1
        }
        notice = made > 0
            ? "多镜导出完成：\(made) 张机位参考图已排在画布上"
            : "截图失败：等片场渲染出来再试"
    }
}

// MARK: - SceneKit stage

/// Holds the live SCNView so export buttons can snapshot through a
/// specific camera node.
final class DirectorRenderer: ObservableObject {
    weak var view: SCNView?
    var cameraNodes: [UUID: SCNNode] = [:]

    func snapshot(cameraID: UUID) -> UIImage? {
        guard let view, let cameraNode = cameraNodes[cameraID]
        else { return nil }
        let previous = view.pointOfView
        view.pointOfView = cameraNode
        let image = view.snapshot()
        view.pointOfView = previous
        return image
    }
}

struct DirectorSceneView: UIViewRepresentable {
    var scene: DirectorScene
    var selectedCameraID: UUID?
    var freeView: Bool
    var renderer: DirectorRenderer

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = UIColor(red: 0.08, green: 0.08,
                                       blue: 0.1, alpha: 1)
        view.antialiasingMode = .multisampling4X
        view.autoenablesDefaultLighting = false
        renderer.view = view
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        let built = DirectorStageBuilder.build(scene: scene)
        // Preserve the free-orbit camera transform across rebuilds.
        let previousFree = context.coordinator.freeCameraNode
        view.scene = built.scene
        renderer.cameraNodes = built.cameraNodes
        renderer.view = view
        if freeView {
            if let previousFree {
                built.freeCameraNode.position = previousFree.position
                built.freeCameraNode.rotation = previousFree.rotation
            }
            view.pointOfView = built.freeCameraNode
            view.allowsCameraControl = true
        } else {
            view.allowsCameraControl = false
            if let id = selectedCameraID,
               let node = built.cameraNodes[id] {
                view.pointOfView = node
            } else {
                view.pointOfView = built.cameraNodes.values.first
            }
        }
        context.coordinator.freeCameraNode = built.freeCameraNode
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator {
        var freeCameraNode: SCNNode?
    }
}

enum DirectorStageBuilder {
    struct Built {
        var scene: SCNScene
        var cameraNodes: [UUID: SCNNode]
        var freeCameraNode: SCNNode
    }

    static func build(scene doc: DirectorScene) -> Built {
        let scene = SCNScene()
        let stage = DirectorPalette.stageHex(for: doc.template)

        // Floor + back/left walls.
        let floor = SCNNode(geometry: SCNPlane(width: 14, height: 12))
        floor.geometry?.firstMaterial = material(hex: stage.floor)
        floor.eulerAngles.x = -Float.pi / 2
        floor.position = SCNVector3(0, 0, -0.5)
        scene.rootNode.addChildNode(floor)

        let backWall = box(width: 14, height: 4.5, depth: 0.15,
                           hex: stage.wall)
        backWall.position = SCNVector3(0, 2.25, -5)
        scene.rootNode.addChildNode(backWall)
        let leftWall = box(width: 0.15, height: 4.5, depth: 12,
                           hex: stage.wall)
        leftWall.position = SCNVector3(-6, 2.25, -0.5)
        scene.rootNode.addChildNode(leftWall)

        // Lights.
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 650
        scene.rootNode.addChildNode(ambient)
        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .directional
        key.light?.intensity = 900
        key.position = SCNVector3(4, 7, 5)
        key.look(at: SCNVector3(0, 0, -1))
        scene.rootNode.addChildNode(key)

        for prop in doc.props {
            scene.rootNode.addChildNode(propNode(prop))
        }
        for char in doc.characters {
            scene.rootNode.addChildNode(characterNode(char))
        }

        var cameraNodes: [UUID: SCNNode] = [:]
        for camera in doc.cameras {
            let node = SCNNode()
            let cam = SCNCamera()
            cam.fieldOfView = CGFloat(camera.fov)
            cam.zNear = 0.05
            cam.zFar = 60
            node.camera = cam
            node.position = SCNVector3(Float(camera.x),
                                       Float(camera.y),
                                       Float(camera.z))
            let yaw = camera.yaw * Double.pi / 180
            let pitch = camera.pitch * Double.pi / 180
            let forward = SCNVector3(
                Float(-sin(yaw) * cos(pitch)),
                Float(-sin(pitch)),
                Float(-cos(yaw) * cos(pitch)))
            node.look(at: SCNVector3(
                node.position.x + forward.x * 10,
                node.position.y + forward.y * 10,
                node.position.z + forward.z * 10))
            scene.rootNode.addChildNode(node)
            cameraNodes[camera.id] = node
        }

        let free = SCNNode()
        let freeCam = SCNCamera()
        freeCam.fieldOfView = 55
        freeCam.zNear = 0.05
        freeCam.zFar = 80
        free.camera = freeCam
        free.position = SCNVector3(5.5, 4.5, 8)
        free.look(at: SCNVector3(0, 0.8, -1))
        scene.rootNode.addChildNode(free)

        return Built(scene: scene, cameraNodes: cameraNodes,
                     freeCameraNode: free)
    }

    // MARK: Geometry helpers

    private static func material(hex: String) -> SCNMaterial {
        let material = SCNMaterial()
        material.diffuse.contents = UIColor(hex: hex)
        material.roughness.contents = 0.9
        return material
    }

    private static func box(width: Double, height: Double,
                            depth: Double, hex: String) -> SCNNode {
        let geometry = SCNBox(width: CGFloat(width),
                              height: CGFloat(height),
                              length: CGFloat(depth),
                              chamferRadius: 0.02)
        geometry.firstMaterial = material(hex: hex)
        return SCNNode(geometry: geometry)
    }

    private static func cylinder(radius: Double, height: Double,
                                 hex: String) -> SCNNode {
        let geometry = SCNCylinder(radius: CGFloat(radius),
                                   height: CGFloat(height))
        geometry.firstMaterial = material(hex: hex)
        return SCNNode(geometry: geometry)
    }

    private static func propNode(_ prop: DirectorProp) -> SCNNode {
        let group = SCNNode()
        let size = prop.size
        let hex = DirectorPalette.propHex(for: prop.kind)
        switch prop.kind {
        case "灯":
            let pole = cylinder(radius: 0.04, height: size.h, hex: hex)
            pole.position.y = Float(size.h / 2)
            group.addChildNode(pole)
            let shade = SCNNode(geometry: SCNSphere(
                radius: CGFloat(0.22 * prop.scale)))
            shade.geometry?.firstMaterial = material(hex: "#FFE9A8")
            shade.position.y = Float(size.h)
            group.addChildNode(shade)
        case "树":
            let trunk = cylinder(radius: 0.09 * prop.scale,
                                 height: size.h * 0.55, hex: "#5D4037")
            trunk.position.y = Float(size.h * 0.275)
            group.addChildNode(trunk)
            let crown = SCNNode(geometry: SCNSphere(
                radius: CGFloat(size.w * 0.55)))
            crown.geometry?.firstMaterial = material(hex: hex)
            crown.position.y = Float(size.h * 0.78)
            group.addChildNode(crown)
        case "柱子":
            let column = cylinder(radius: size.w / 2, height: size.h,
                                  hex: hex)
            column.position.y = Float(size.h / 2)
            group.addChildNode(column)
        case "车":
            let body = box(width: size.w, height: size.h * 0.55,
                           depth: size.d, hex: hex)
            body.position.y = Float(size.h * 0.42)
            group.addChildNode(body)
            let cabin = box(width: size.w * 0.85, height: size.h * 0.45,
                            depth: size.d * 0.45, hex: "#263238")
            cabin.position = SCNVector3(0, Float(size.h * 0.85),
                                        Float(-size.d * 0.05))
            group.addChildNode(cabin)
            for dx in [-size.w / 2, size.w / 2] {
                for dz in [-size.d / 3, size.d / 3] {
                    let wheel = cylinder(radius: 0.32 * prop.scale,
                                         height: 0.18, hex: "#111111")
                    wheel.eulerAngles.z = Float.pi / 2
                    wheel.position = SCNVector3(Float(dx),
                                                Float(0.32 * prop.scale),
                                                Float(dz))
                    group.addChildNode(wheel)
                }
            }
        default:
            let body = box(width: size.w, height: size.h,
                           depth: size.d, hex: hex)
            body.position.y = Float(size.h / 2)
            group.addChildNode(body)
            if prop.kind == "沙发" {
                let back = box(width: size.w, height: size.h * 0.7,
                               depth: 0.22, hex: hex)
                back.position = SCNVector3(
                    0, Float(size.h * 0.85),
                    Float(-size.d / 2 + 0.11))
                group.addChildNode(back)
            }
        }
        group.position = SCNVector3(Float(prop.x), 0, Float(prop.z))
        group.eulerAngles.y = Float(prop.rotation * Double.pi / 180)
        return group
    }

    private static func characterNode(_ char: DirectorChar) -> SCNNode {
        let group = SCNNode()
        let hex = DirectorPalette.characterHex[char.color] ?? "#E86C36"
        let sitting = char.pose == "坐"

        // Body capsule + head; geometry front faces +z.
        let bodyHeight: Double = sitting ? 0.75 : 1.15
        let body = SCNNode(geometry: SCNCapsule(
            capRadius: 0.22, height: CGFloat(bodyHeight)))
        body.geometry?.firstMaterial = material(hex: hex)
        body.position.y = Float(sitting ? 0.72 : 0.88)
        if char.pose == "走" { body.eulerAngles.x = 0.14 }
        group.addChildNode(body)

        let head = SCNNode(geometry: SCNSphere(radius: 0.21))
        head.geometry?.firstMaterial = material(hex: "#F2C9A0")
        head.position.y = Float(sitting ? 1.32 : 1.66)
        group.addChildNode(head)

        // Arms: capsules at the sides; 挥手 raises the right arm,
        // 走 swings both, 坐 rests them forward.
        for side in [-1.0, 1.0] {
            let arm = SCNNode(geometry: SCNCapsule(
                capRadius: 0.07, height: 0.62))
            arm.geometry?.firstMaterial = material(hex: hex)
            arm.position = SCNVector3(Float(side * 0.32),
                                      Float(sitting ? 0.78 : 1.02), 0)
            switch char.pose {
            case "挥手" where side > 0:
                arm.position = SCNVector3(0.34, 1.5, 0)
                arm.eulerAngles.z = -2.7
            case "走":
                arm.eulerAngles.x = Float(side > 0 ? 0.6 : -0.6)
            case "坐":
                arm.eulerAngles.x = -0.7
            default:
                arm.eulerAngles.z = Float(side * 0.12)
            }
            group.addChildNode(arm)
        }

        // Legs: standing/walking strides, sitting thighs forward.
        for side in [-1.0, 1.0] {
            let leg = SCNNode(geometry: SCNCapsule(
                capRadius: 0.09, height: 0.72))
            leg.geometry?.firstMaterial = material(hex: "#374151")
            if sitting {
                leg.position = SCNVector3(Float(side * 0.13), 0.45, 0.22)
                leg.eulerAngles.x = Float.pi / 2.3
            } else {
                leg.position = SCNVector3(Float(side * 0.13), 0.36, 0)
                if char.pose == "走" {
                    leg.eulerAngles.x = Float(side > 0 ? -0.55 : 0.55)
                }
            }
            group.addChildNode(leg)
        }

        group.position = SCNVector3(Float(char.x), 0, Float(char.z))
        // Model rotation 0 faces -z; geometry front is +z.
        group.eulerAngles.y = Float(
            (180 + char.rotation) * Double.pi / 180)
        return group
    }
}

extension UIColor {
    convenience init(hex: String) {
        var value: UInt64 = 0
        let cleaned = hex.trimmingCharacters(
            in: CharacterSet(charactersIn: "#"))
        Scanner(string: cleaned).scanHexInt64(&value)
        self.init(red: CGFloat((value >> 16) & 0xFF) / 255,
                  green: CGFloat((value >> 8) & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255,
                  alpha: 1)
    }
}
