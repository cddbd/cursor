import SwiftUI
import PhotosUI

/// 主体卡编辑区（角色/场景/道具）：设定描述、最多 8 张参考图、
/// 版本号、锁定。图片/视频提示词里 @名字 引用，生成时注入设定+参考图。
struct SubjectCardSections: View {
    @EnvironmentObject var store: AppStore
    var projectID: UUID
    var cardID: UUID
    /// Called after a rename so a canvas subject node can sync its title.
    var onRename: ((String) -> Void)? = nil

    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var snapshot: SubjectCard? = nil
    @State private var noticeText: String? = nil

    private var card: SubjectCard? {
        store.subject(projectID: projectID, subjectID: cardID)
    }
    private var project: Project? { store.project(id: projectID) }

    var body: some View {
        if let card {
            Section("主体设定") {
                Picker("类型", selection: binding(\SubjectCard.kind, fallback: "角色")) {
                    ForEach(SubjectCard.kinds, id: \.self) { Text($0).tag($0) }
                }
                .disabled(card.locked)
                HStack {
                    Text("@").foregroundColor(Theme.accent).fontWeight(.semibold)
                    TextField("主体名（提示词里 @这个名字）",
                              text: Binding(
                                get: { card.name },
                                set: { v in
                                    guard !card.locked else { return }
                                    store.updateSubject(projectID: projectID,
                                                        subjectID: cardID) {
                                        if !$0.locked { $0.name = v }
                                    }
                                    onRename?(v)
                                }))
                        .submitLabel(.done)
                        .disabled(card.locked)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("设定描述（生成时注入提示词）")
                        .font(.caption).foregroundColor(Theme.muted)
                    TextEditor(text: binding(\SubjectCard.desc, fallback: ""))
                        .frame(minHeight: 90)
                        .disabled(card.locked)
                }
                Toggle("锁定定稿（只读，防误改；锁定后不能删卡）",
                       isOn: binding(\SubjectCard.locked, fallback: false,
                                     allowWhenLocked: true))
                if card.name.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text("主体名是空的，提示词里没法 @引用，先起个名字。")
                        .font(.caption).foregroundColor(.orange)
                } else if (project?.subjects ?? []).contains(where: {
                    $0.id != card.id && $0.name == card.name
                }) {
                    Text("已有另一张主体卡叫 @\(card.name)，@引用只能命中第一张，改个名字区分。")
                        .font(.caption).foregroundColor(.orange)
                }
                if card.name.contains(where: { " \t\n，。；：、！？,.!?;:()[]{}".contains($0) }) {
                    Text("名字里有空格或标点，@引用时容易断开，建议只用文字和数字。")
                        .font(.caption).foregroundColor(.orange)
                }
                if let noticeText {
                    Text(noticeText).font(.caption).foregroundColor(Theme.accent)
                }
                HStack {
                    Text("版本 v\(card.version)（改动设定后自动升一版）")
                        .font(.subheadline)
                    Spacer()
                    Button("升一版") {
                        store.updateSubject(projectID: projectID, subjectID: cardID) {
                            if !$0.locked { $0.version += 1 }
                        }
                    }
                    .disabled(card.locked)
                }
            }
            Section("参考图（\(card.refFiles.count)/\(SubjectCard.maxRefFiles)）") {
                if card.refFiles.isEmpty {
                    Text("还没有参考图。加几张定妆/场景图，生成时自动作参考。")
                        .font(.subheadline).foregroundColor(Theme.muted)
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10),
                                        GridItem(.flexible(), spacing: 10),
                                        GridItem(.flexible(), spacing: 10),
                                        GridItem(.flexible(), spacing: 10)],
                              spacing: 10) {
                        ForEach(card.refFiles, id: \.self) { file in
                            refThumb(file: file, locked: card.locked)
                        }
                    }
                    .padding(.vertical, 4)
                }
                let missing = card.refFiles.filter {
                    !FileManager.default.fileExists(
                        atPath: store.refsDir.appendingPathComponent($0).path)
                }.count
                if missing > 0 {
                    Text("\(missing) 张参考图文件已丢失，生成时不会带上；删掉后重新添加。")
                        .font(.caption).foregroundColor(.orange)
                }
                PhotosPicker(selection: $pickerItems,
                             maxSelectionCount: max(1, SubjectCard.maxRefFiles
                                                    - card.refFiles.count),
                             matching: .images) {
                    Label("从相册加参考图", systemImage: "photo.on.rectangle.angled")
                }
                .disabled(card.locked || card.refFiles.count >= SubjectCard.maxRefFiles)
            }
            .onChange(of: pickerItems) { items in
                guard !items.isEmpty else { return }
                pickerItems = []
                Task { await addRefImages(items) }
            }
            .onAppear { if snapshot == nil { snapshot = card } }
            .onDisappear { finalizeEdits() }
        } else {
            Section {
                Text("主体卡已不存在").foregroundColor(Theme.muted)
            }
        }
    }

    private func refThumb(file: String, locked: Bool) -> some View {
        ZStack(alignment: .topTrailing) {
            if let image = UIImage(contentsOfFile:
                store.refsDir.appendingPathComponent(file).path) {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(height: 72).clipped().cornerRadius(10)
            } else {
                Rectangle().fill(Theme.card).frame(height: 72).cornerRadius(10)
                    .overlay(Image(systemName: "photo").foregroundColor(Theme.muted))
            }
            if !locked {
                Button {
                    store.updateSubject(projectID: projectID, subjectID: cardID) {
                        if !$0.locked {
                            $0.refFiles.removeAll(where: { $0 == file })
                        }
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.white)
                        .background(Circle().fill(Color.black.opacity(0.55)))
                }
                .padding(3)
            }
        }
    }

    /// Desktop bumps the entity-card version on save. Mobile autosaves
    /// per keystroke, so bump once when editing ends if the content
    /// actually changed — and keep linked subject nodes' prompt (the
    /// stale copy used if the card is later deleted) in sync.
    private func finalizeEdits() {
        guard let before = snapshot, let now = card else { return }
        let changed = before.name != now.name || before.kind != now.kind
            || before.desc != now.desc || before.refFiles != now.refFiles
        // Refresh the snapshot either way: onDisappear can fire when
        // the Form section scrolls out, and re-firing with a stale
        // snapshot would bump the version again for the same edit.
        snapshot = now
        guard changed, !now.locked else { return }
        store.updateSubject(projectID: projectID, subjectID: cardID) {
            if !$0.locked { $0.version += 1 }
        }
        store.mutateProject(id: projectID) { p in
            for ni in p.nodes.indices where p.nodes[ni].subjectID == cardID {
                p.nodes[ni].prompt = now.desc
                if !now.name.isEmpty { p.nodes[ni].title = now.name }
            }
        }
    }

    private func addRefImages(_ items: [PhotosPickerItem]) async {
        var added = 0
        for item in items {
            guard let current = card, !current.locked,
                  current.refFiles.count < SubjectCard.maxRefFiles else { break }
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data),
                  let jpeg = image.jpegData(compressionQuality: 0.85) else { continue }
            let name = "subject-\(cardID.uuidString)-\(UUID().uuidString.prefix(8)).jpg"
            try? jpeg.write(to: store.refsDir.appendingPathComponent(name),
                            options: [.atomic])
            store.updateSubject(projectID: projectID, subjectID: cardID) {
                if !$0.locked, $0.refFiles.count < SubjectCard.maxRefFiles {
                    $0.refFiles.append(name)
                }
            }
            added += 1
        }
        if added < items.count {
            noticeText = "只加了 \(added)/\(items.count) 张（已锁定、已满 \(SubjectCard.maxRefFiles) 张或图片读不出来）"
        } else if added > 0 {
            noticeText = "已加 \(added) 张参考图"
        }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<SubjectCard, T>,
                            fallback: T,
                            allowWhenLocked: Bool = false) -> Binding<T> {
        Binding(
            get: { card?[keyPath: keyPath] ?? fallback },
            set: { value in
                store.updateSubject(projectID: projectID, subjectID: cardID) {
                    // Locked定稿 blocks every edit except unlocking
                    // itself, even if a control slips past .disabled.
                    if $0.locked && !allowWhenLocked { return }
                    $0[keyPath: keyPath] = value
                }
            })
    }
}

/// 主体节点编辑区：关联的主体卡，或从主体库关联 / 新建。
struct SubjectEditorSections: View {
    @EnvironmentObject var store: AppStore
    var projectID: UUID
    var nodeID: UUID

    private var node: CanvasNode? { store.node(projectID: projectID, nodeID: nodeID) }
    private var project: Project? { store.project(id: projectID) }

    var body: some View {
        if let node, let subjectID = node.subjectID,
           store.subject(projectID: projectID, subjectID: subjectID) != nil {
            SubjectCardSections(projectID: projectID, cardID: subjectID) { name in
                store.updateNode(projectID: projectID, nodeID: nodeID) {
                    $0.title = name.isEmpty ? $0.title : name
                }
            }
            Section {
                let locked = store.subject(projectID: projectID,
                                           subjectID: subjectID)?.locked
                    ?? false
                Button(role: .destructive) {
                    store.deleteSubject(projectID: projectID, subjectID: subjectID)
                } label: {
                    Label("删除这张主体卡", systemImage: "trash")
                }
                .disabled(locked)
                .opacity(locked ? 0.55 : 1)
                Text(locked
                     ? "主体卡已锁定定稿，先解锁才能删除。"
                     : "删卡不删节点；节点会变成未关联状态。提示词里的 @引用将不再注入。")
                    .font(.caption).foregroundColor(Theme.muted)
            }
        } else {
            Section("关联主体卡") {
                Text("这个节点还没关联主体卡。新建一张，或从主体库选一张。")
                    .font(.subheadline).foregroundColor(Theme.muted)
                Button {
                    let card = SubjectCard(
                        name: SubjectRef.uniqueName(
                            base: node?.title ?? "新主体",
                            existing: (project?.subjects ?? []).map { $0.name }),
                        kind: "角色", desc: node?.prompt ?? "")
                    store.addSubject(projectID: projectID, card: card)
                    store.updateNode(projectID: projectID, nodeID: nodeID) {
                        $0.subjectID = card.id
                    }
                } label: {
                    Label("新建主体卡并关联", systemImage: "plus.circle")
                }
                if let subjects = project?.subjects, !subjects.isEmpty {
                    ForEach(subjects) { card in
                        Button {
                            store.updateNode(projectID: projectID, nodeID: nodeID) {
                                $0.subjectID = card.id
                                $0.title = card.name
                            }
                        } label: {
                            HStack {
                                Text("@\(card.name)")
                                Spacer()
                                Text(card.kind).foregroundColor(Theme.muted)
                            }
                        }
                    }
                }
            }
        }
    }
}

/// 项目主体库：全部主体卡列表，可新增、编辑、插入画布、删除。
struct SubjectLibraryView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    var projectID: UUID

    @State private var editingCardID: UUID? = nil

    private var project: Project? { store.project(id: projectID) }

    var body: some View {
        NavigationStack {
            List {
                if let subjects = project?.subjects, !subjects.isEmpty {
                    ForEach(subjects) { card in
                        HStack(spacing: 10) {
                            if let first = card.refFiles.first,
                               let image = UIImage(contentsOfFile:
                                   store.refsDir.appendingPathComponent(first).path) {
                                Image(uiImage: image).resizable().scaledToFill()
                                    .frame(width: 44, height: 44)
                                    .clipped().cornerRadius(9)
                            } else {
                                Image(systemName: "person.crop.rectangle")
                                    .frame(width: 44, height: 44)
                                    .foregroundColor(Theme.muted)
                                    .background(Theme.card).cornerRadius(9)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text("@\(card.name) · \(card.kind)")
                                    .font(.subheadline).fontWeight(.semibold)
                                Text(card.desc.isEmpty ? "未写设定" : card.desc)
                                    .font(.caption).foregroundColor(Theme.muted)
                                    .lineLimit(1)
                                Text("参考图 \(card.refFiles.count) 张 · v\(card.version)\(card.locked ? " · 已锁定" : "")")
                                    .font(.caption2).foregroundColor(Theme.muted)
                            }
                            Spacer()
                            Button("插入画布") { insertNode(card) }
                                .font(.caption).fontWeight(.semibold)
                                .foregroundColor(Theme.accent)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { editingCardID = card.id }
                    }
                    .onDelete { offsets in
                        guard let subjects = project?.subjects else { return }
                        for idx in offsets where subjects.indices.contains(idx) {
                            // Locked定稿 cards must be unlocked first.
                            if !subjects[idx].locked {
                                store.deleteSubject(
                                    projectID: projectID,
                                    subjectID: subjects[idx].id)
                            }
                        }
                    }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "person.crop.rectangle")
                            .font(.largeTitle).foregroundColor(Theme.muted)
                        Text("主体库还是空的")
                            .font(.headline)
                        Text("给角色、场景、道具建主体卡，\n提示词里 @名字 就能保持一致性")
                            .multilineTextAlignment(.center)
                            .font(.subheadline).foregroundColor(Theme.muted)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .listRowBackground(Color.clear)
                }
                Section {
                    Button {
                        let card = SubjectCard(
                            name: SubjectRef.uniqueName(
                                base: "新主体",
                                existing: (project?.subjects ?? []).map { $0.name }),
                            kind: "角色", desc: "")
                        store.addSubject(projectID: projectID, card: card)
                        editingCardID = card.id
                    } label: {
                        Label("新建主体卡", systemImage: "plus.circle")
                    }
                }
            }
            .navigationTitle("主体库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(item: Binding(
                get: { editingCardID.map { IdentifiedID(id: $0) } },
                set: { editingCardID = $0?.id })) { item in
                NavigationStack {
                    Form {
                        SubjectCardSections(projectID: projectID, cardID: item.id)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .keyboardDoneToolbar()
                    .navigationTitle("编辑主体卡")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { editingCardID = nil }
                        }
                    }
                }
                .environmentObject(store)
            }
        }
    }

    private struct IdentifiedID: Identifiable { var id: UUID }

    private func insertNode(_ card: SubjectCard) {
        // Spawn in a free spot near the existing layout and ask the
        // canvas to frame it — fixed world coordinates landed
        // off-screen or on top of other nodes.
        let existing = (project?.nodes ?? []).map {
            CGRect(x: $0.x, y: $0.y, width: 210, height: 250)
        }
        let center = existing.isEmpty
            ? CGPoint(x: 145, y: 185)
            : CGPoint(x: existing.map { $0.midX }.reduce(0, +)
                        / CGFloat(existing.count),
                      y: existing.map { $0.midY }.reduce(0, +)
                        / CGFloat(existing.count))
        let spawn = CanvasMath.freeSpawnPosition(
            center: center, size: CGSize(width: 210, height: 250),
            existing: existing)
        let node = CanvasNode(
            kind: .subject, title: card.name, prompt: card.desc,
            x: Double(spawn.x - 105), y: Double(spawn.y - 125),
            subjectID: card.id)
        store.mutateProject(id: projectID) { $0.nodes.append(node) }
        store.requestCanvasFocus(ids: [node.id])
        dismiss()
    }
}
