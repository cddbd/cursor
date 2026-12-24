import SwiftUI
import UniformTypeIdentifiers

/// Phase 6: 技能 / 工作流 / 案例库. Presented as a sheet from the
/// assistant, projects and canvas (wrapped in a NavigationStack by
/// the presenter), or pushed from 我的. `openProject` jumps to a
/// canvas in the presenter's stack; without it, RootView's
/// pendingOpenProjectID / pendingAssistantInput routing is used.
struct SkillsView: View {
    @EnvironmentObject var store: AppStore
    var openProject: ((UUID) -> Void)? = nil
    var onClose: (() -> Void)? = nil

    @State private var tab: Int   // 0 技能 1 工作流 2 案例
    @State private var search = ""
    @State private var caseCategory = "全部"
    @State private var detailSkill: SkillDef? = nil
    @State private var detailWorkflow: WorkflowTemplate? = nil
    @State private var detailCase: CaseTemplate? = nil
    @State private var showCreateSkill = false
    @State private var showPasteImport = false
    @State private var showFileImporter = false
    @State private var notice: String? = nil
    @State private var shareFile: ShareFile? = nil

    private struct ShareFile: Identifiable {
        var url: URL
        var id: String { url.absoluteString }
    }

    init(initialTab: Int = 0,
         openProject: ((UUID) -> Void)? = nil,
         onClose: (() -> Void)? = nil) {
        self.openProject = openProject
        self.onClose = onClose
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        VStack(spacing: 10) {
            Picker("分类", selection: $tab) {
                Text("技能").tag(0)
                Text("工作流").tag(1)
                Text("案例").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            searchField
            Text(countLine)
                .font(.caption).foregroundColor(Theme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
            switch tab {
            case 1: workflowList
            case 2: caseWall
            default: skillList
            }
        }
        .background(Theme.bg)
        .keyboardDoneToolbar()
        .navigationTitle("技能 · 工作流 · 案例")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if tab == 0 {
                    Menu {
                        Button { showCreateSkill = true } label: {
                            Label("新建技能", systemImage: "plus.circle")
                        }
                        Button { showPasteImport = true } label: {
                            Label("粘贴 SKILL.md 导入",
                                  systemImage: "doc.on.clipboard")
                        }
                        Button { showFileImporter = true } label: {
                            Label("从文件导入 SKILL.md",
                                  systemImage: "square.and.arrow.down")
                        }
                    } label: {
                        Image(systemName: "plus.circle.fill").font(.title3)
                    }
                }
                if let onClose {
                    Button("完成") { onClose() }
                        .fontWeight(.semibold)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let notice {
                Text(notice)
                    .font(.subheadline).foregroundColor(.white)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Theme.card).cornerRadius(12)
                    .overlay(RoundedRectangle(cornerRadius: 12)
                        .stroke(Theme.cardBorder, lineWidth: 1))
                    .padding(.bottom, 28).padding(.horizontal, 16)
                    .onTapGesture { self.notice = nil }
            }
        }
        .sheet(item: $detailSkill) { skill in skillDetail(skill) }
        .sheet(item: $detailWorkflow) { wf in workflowDetail(wf) }
        .sheet(item: $detailCase) { item in caseDetail(item) }
        .sheet(isPresented: $showCreateSkill) {
            SkillEditorSheet { skill in
                let existed = store.customSkills.contains {
                    $0.id == skill.id }
                let saved = store.addCustomSkill(skill)
                notice = existed
                    ? "技能「\(saved.name)」已更新（同名自定义技能被覆盖）"
                    : "技能「\(saved.name)」已保存"
            }
            .environmentObject(store)
        }
        .sheet(isPresented: $showPasteImport) {
            SkillPasteImportSheet { text in
                let before = Set(store.customSkills.map { $0.id })
                if let skill = store.importSkillMD(text: text) {
                    notice = before.contains(skill.id)
                        ? "已更新技能「\(skill.name)」（同名自定义技能被覆盖）"
                        : "已导入技能「\(skill.name)」"
                    return true
                }
                return false
            }
        }
        .sheet(item: $shareFile) { file in
            ShareSheet(items: [file.url])
        }
        .fileImporter(isPresented: $showFileImporter,
                      allowedContentTypes: Self.importTypes,
                      allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else {
                    notice = "导入失败：读不到文件内容"
                    return
                }
                let text = String(data: data, encoding: .utf8)
                    ?? String(decoding: data, as: UTF8.self)
                let before = Set(store.customSkills.map { $0.id })
                if let skill = store.importSkillMD(text: text) {
                    notice = before.contains(skill.id)
                        ? "已更新技能「\(skill.name)」（同名自定义技能被覆盖）"
                        : "已导入技能「\(skill.name)」"
                } else {
                    notice = "导入失败：文件里没有可用的技能提示词"
                }
            case .failure(let error):
                notice = "导入失败：\(error.localizedDescription)"
            }
        }
    }

    private static var importTypes: [UTType] {
        var types: [UTType] = [.plainText, .text]
        if let md = UTType(filenameExtension: "md") { types.append(md) }
        return types
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundColor(Theme.muted)
            TextField(tab == 0 ? "搜技能" : (tab == 1 ? "搜工作流" : "搜案例"),
                      text: $search)
                .autocapitalization(.none).autocorrectionDisabled()
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(Theme.muted)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Theme.card).cornerRadius(12)
        .padding(.horizontal, 16)
    }

    /// Counts from the same filtered lists the tabs render.
    private var countLine: String {
        switch tab {
        case 1:
            return "工作流 \(filteredWorkflows.count) 个（内置 \(filteredWorkflows.filter { $0.builtin }.count) · 我的 \(filteredWorkflows.filter { !$0.builtin }.count)）"
        case 2:
            return "案例 \(filteredCases.count) 个"
        default:
            let enabled = filteredSkills.filter { $0.enabled }.count
            return "技能 \(filteredSkills.count) 个（启用 \(enabled) 个"
                + (store.activeSkill.map { "，当前「\($0.name)」" } ?? "")
                + "）"
        }
    }

    private func matches(_ fields: [String]) -> Bool {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        return fields.contains { $0.localizedCaseInsensitiveContains(q) }
    }

    // MARK: Skills tab

    private var filteredSkills: [SkillDef] {
        store.allSkills.filter {
            matches([$0.name, $0.desc, $0.category] + $0.tags)
        }
    }

    private var skillCategories: [String] {
        let present = Set(filteredSkills.map { $0.category })
        let known = (SkillCatalog.categories + [SkillCatalog.customCategory])
            .filter { present.contains($0) }
        let extra = present.subtracting(known).sorted()
        return known + extra
    }

    private var skillList: some View {
        List {
            if let active = store.activeSkill {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "wand.and.stars")
                            .foregroundColor(Theme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("当前技能「\(active.name)」")
                                .font(.subheadline).fontWeight(.semibold)
                                .foregroundColor(.white)
                            Text("助手下一条消息起按它的方法工作")
                                .font(.caption).foregroundColor(Theme.muted)
                        }
                        Spacer()
                        Button("取消") { store.setActiveSkill(id: nil) }
                            .font(.subheadline).foregroundColor(Theme.accent)
                    }
                    .listRowBackground(Theme.card)
                }
            }
            ForEach(skillCategories, id: \.self) { category in
                Section(category) {
                    ForEach(filteredSkills.filter { $0.category == category }) { skill in
                        skillRow(skill)
                    }
                }
            }
            if filteredSkills.isEmpty {
                Text("没有匹配的技能，换个关键词或点右上角新建/导入")
                    .font(.subheadline).foregroundColor(Theme.muted)
                    .listRowBackground(Theme.card)
            }
            Section {
                Color.clear.frame(height: 40)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
    }

    private func skillRow(_ skill: SkillDef) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(skill.name).font(.subheadline).fontWeight(.semibold)
                        .foregroundColor(.white)
                    if store.activeSkillID == skill.id {
                        Text("当前").font(.caption2).fontWeight(.bold)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Theme.accent).foregroundColor(.white)
                            .clipShape(Capsule())
                    }
                    if !skill.builtin {
                        Text("自定义").font(.caption2)
                            .foregroundColor(Theme.muted)
                    }
                }
                Text(skill.desc).font(.caption).foregroundColor(Theme.muted)
                    .lineLimit(2)
                if !skill.tags.isEmpty {
                    Text(skill.tags.map { "#\($0)" }.joined(separator: " "))
                        .font(.caption2).foregroundColor(Theme.accent)
                        .lineLimit(1)
                }
            }
            Spacer()
            Toggle("", isOn: Binding(
                get: { skill.enabled },
                set: { store.setSkillEnabled(id: skill.id, enabled: $0) }))
                .labelsHidden()
        }
        .contentShape(Rectangle())
        .onTapGesture { detailSkill = skill }
        .listRowBackground(Theme.card)
        .swipeActions(edge: .trailing) {
            if !skill.builtin {
                Button(role: .destructive) {
                    store.deleteCustomSkill(id: skill.id)
                    notice = "技能「\(skill.name)」已删除"
                } label: { Label("删除", systemImage: "trash") }
            }
        }
    }

    private func skillDetail(_ passed: SkillDef) -> some View {
        let skill = store.allSkills.first(where: { $0.id == passed.id })
            ?? passed
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        Text(skill.category).font(.caption).fontWeight(.semibold)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Theme.card).foregroundColor(Theme.accent)
                            .clipShape(Capsule())
                        Text(skill.builtin ? "内置技能" : "自定义技能")
                            .font(.caption).foregroundColor(Theme.muted)
                        Spacer()
                    }
                    Text(skill.desc).font(.body)
                        .foregroundColor(.white.opacity(0.92))
                    if !skill.tags.isEmpty {
                        Text(skill.tags.map { "#\($0)" }
                            .joined(separator: "  "))
                            .font(.caption).foregroundColor(Theme.accent)
                    }
                    Text("技能提示词").font(.headline).foregroundColor(.white)
                    Text(skill.systemPrompt)
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.9))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12).background(Theme.card).cornerRadius(14)
                        .overlay(RoundedRectangle(cornerRadius: 14)
                            .stroke(Theme.cardBorder, lineWidth: 1))
                    Toggle("启用这个技能", isOn: Binding(
                        get: { skill.enabled },
                        set: { store.setSkillEnabled(
                            id: skill.id, enabled: $0) }))
                        .foregroundColor(.white)
                    if store.activeSkillID == skill.id {
                        Button {
                            store.setActiveSkill(id: nil)
                            notice = "已取消当前技能"
                        } label: {
                            Label("取消当前技能", systemImage: "xmark.circle")
                                .fontWeight(.semibold)
                        }
                        .foregroundColor(Theme.accent)
                    } else {
                        PrimaryButton(title: "设为当前技能",
                                      icon: "wand.and.stars") {
                            store.setActiveSkill(id: skill.id)
                            notice = "当前技能「\(skill.name)」，助手下一条消息起生效"
                        }
                    }
                    Button {
                        do {
                            shareFile = ShareFile(
                                url: try store.exportSkillToFile(skill))
                        } catch {
                            notice = "导出失败：\(error.localizedDescription)"
                        }
                    } label: {
                        Label("导出 SKILL.md 分享",
                              systemImage: "square.and.arrow.up")
                    }
                    .foregroundColor(Theme.accent)
                    if !skill.builtin {
                        Button(role: .destructive) {
                            store.deleteCustomSkill(id: skill.id)
                            detailSkill = nil
                            notice = "技能「\(skill.name)」已删除"
                        } label: {
                            Label("删除这个技能", systemImage: "trash")
                        }
                    }
                }
                .padding(16)
                .padding(.bottom, 32)
            }
            .background(Theme.bg)
            .navigationTitle(skill.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { detailSkill = nil }
                }
            }
        }
    }

    // MARK: Workflows tab

    private var filteredWorkflows: [WorkflowTemplate] {
        store.allWorkflows.filter {
            matches([$0.name, $0.desc, $0.category])
        }
    }

    private var workflowList: some View {
        List {
            let builtins = filteredWorkflows.filter { $0.builtin }
            let customs = filteredWorkflows.filter { !$0.builtin }
            if !builtins.isEmpty {
                Section("内置工作流") {
                    ForEach(builtins) { wf in workflowRow(wf) }
                }
            }
            if !customs.isEmpty {
                Section("我的模板") {
                    ForEach(customs) { wf in workflowRow(wf) }
                }
            }
            if filteredWorkflows.isEmpty {
                Text("没有匹配的工作流。在画布里多选节点或长按分组，可以存为自己的模板。")
                    .font(.subheadline).foregroundColor(Theme.muted)
                    .listRowBackground(Theme.card)
            }
            Section {
                Color.clear.frame(height: 40)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
    }

    private func workflowRow(_ wf: WorkflowTemplate) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "square.stack.3d.up")
                    .foregroundColor(Theme.accent).font(.caption)
                Text(wf.name).font(.subheadline).fontWeight(.semibold)
                    .foregroundColor(.white)
                Spacer()
                Text("\(wf.category) · \(wf.effectiveNodeCount) 节点")
                    .font(.caption2).foregroundColor(Theme.muted)
            }
            Text(wf.desc).font(.caption).foregroundColor(Theme.muted)
                .lineLimit(2)
            Text(wf.nodes.prefix(5).map { $0.title }
                .joined(separator: " → ")
                 + (wf.nodes.count > 5 ? " → …" : ""))
                .font(.caption2).foregroundColor(Theme.accent)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
        .onTapGesture { detailWorkflow = wf }
        .listRowBackground(Theme.card)
        .contextMenu {
            Button { applyWorkflow(wf, newProject: false) } label: {
                Label("应用到当前项目", systemImage: "square.grid.3x3")
            }
            Button { applyWorkflow(wf, newProject: true) } label: {
                Label("新建项目并打开画布", systemImage: "folder.badge.plus")
            }
            if !wf.builtin {
                Button(role: .destructive) {
                    store.deleteCustomWorkflow(id: wf.id)
                    notice = "模板「\(wf.name)」已删除"
                } label: { Label("删除模板", systemImage: "trash") }
            }
        }
        .swipeActions(edge: .trailing) {
            if !wf.builtin {
                Button(role: .destructive) {
                    store.deleteCustomWorkflow(id: wf.id)
                    notice = "模板「\(wf.name)」已删除"
                } label: { Label("删除", systemImage: "trash") }
            }
        }
    }

    private func workflowDetail(_ wf: WorkflowTemplate) -> some View {
        let titleByKey = Dictionary(
            wf.nodes.map { ($0.key, $0.title) },
            uniquingKeysWith: { first, _ in first })
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("\(wf.category) · \(wf.effectiveNodeCount) 个节点 · \(wf.connections.count) 条连线")
                        .font(.caption).foregroundColor(Theme.muted)
                    Text(wf.desc).font(.body)
                        .foregroundColor(.white.opacity(0.92))
                    Text("节点链").font(.headline).foregroundColor(.white)
                    ForEach(wf.nodes) { node in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: node.kind.icon)
                                .foregroundColor(Theme.accent)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(node.title)（\(node.kind.label)）")
                                    .font(.subheadline).fontWeight(.semibold)
                                    .foregroundColor(.white)
                                if !node.prompt.isEmpty {
                                    Text(node.prompt).font(.caption)
                                        .foregroundColor(Theme.muted)
                                        .lineLimit(2)
                                }
                            }
                            Spacer()
                        }
                        .padding(10).background(Theme.card).cornerRadius(12)
                    }
                    if !wf.connections.isEmpty {
                        Text("连线").font(.headline).foregroundColor(.white)
                        ForEach(Array(wf.connections.enumerated()),
                                id: \.offset) { _, conn in
                            Text("\(titleByKey[conn.from] ?? conn.from) → \(titleByKey[conn.to] ?? conn.to)")
                                .font(.caption).foregroundColor(Theme.muted)
                        }
                    }
                    PrimaryButton(title: "应用到当前项目",
                                  icon: "square.grid.3x3") {
                        applyWorkflow(wf, newProject: false)
                    }
                    Button {
                        applyWorkflow(wf, newProject: true)
                    } label: {
                        Label("新建项目并打开画布",
                              systemImage: "folder.badge.plus")
                            .fontWeight(.semibold)
                    }
                    .foregroundColor(Theme.accent)
                    if !wf.builtin {
                        Button(role: .destructive) {
                            store.deleteCustomWorkflow(id: wf.id)
                            detailWorkflow = nil
                            notice = "模板「\(wf.name)」已删除"
                        } label: {
                            Label("删除这个模板", systemImage: "trash")
                        }
                    }
                }
                .padding(16)
                .padding(.bottom, 32)
            }
            .background(Theme.bg)
            .navigationTitle(wf.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { detailWorkflow = nil }
                }
            }
        }
    }

    private func applyWorkflow(_ wf: WorkflowTemplate, newProject: Bool) {
        guard wf.effectiveNodeCount > 0 else {
            notice = "工作流「\(wf.name)」是空的，没有可建的节点"
            return
        }
        let projectID: UUID
        if newProject {
            projectID = store.applyWorkflowToNewProject(template: wf).id
        } else if let current = store.currentProject {
            store.applyWorkflow(projectID: current.id, template: wf)
            projectID = current.id
        } else {
            projectID = store.applyWorkflowToNewProject(template: wf).id
        }
        detailWorkflow = nil
        openCanvas(projectID)
    }

    private func openCanvas(_ projectID: UUID) {
        if let openProject {
            openProject(projectID)
        } else {
            store.pendingOpenProjectID = projectID
        }
        onClose?()
    }

    // MARK: Cases tab

    private var filteredCases: [CaseTemplate] {
        CaseCatalog.builtin.filter {
            (caseCategory == "全部" || $0.category == caseCategory)
                && matches([$0.name, $0.desc, $0.category, $0.style])
        }
    }

    private var caseWall: some View {
        VStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(["全部"] + CaseCatalog.categories, id: \.self) { cat in
                        Button {
                            caseCategory = cat
                        } label: {
                            Text(cat).font(.caption).fontWeight(.medium)
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(caseCategory == cat
                                            ? Theme.accent : Theme.card)
                                .foregroundColor(caseCategory == cat
                                                 ? .white : Theme.muted)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
            ScrollView {
                if filteredCases.isEmpty {
                    Text("没有匹配的案例")
                        .font(.subheadline).foregroundColor(Theme.muted)
                        .padding(.top, 60)
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                                        GridItem(.flexible(), spacing: 12)],
                              spacing: 12) {
                        ForEach(filteredCases) { item in
                            caseCard(item)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 48)
                }
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private func caseCard(_ item: CaseTemplate) -> some View {
        Button { detailCase = item } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(item.category).font(.caption2).fontWeight(.bold)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Theme.accent.opacity(0.18))
                        .foregroundColor(Theme.accent)
                        .clipShape(Capsule())
                    Spacer()
                    Image(systemName: "play.rectangle")
                        .foregroundColor(Theme.muted).font(.caption)
                }
                Text(item.name).font(.subheadline).fontWeight(.semibold)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                Text(item.desc).font(.caption).foregroundColor(Theme.muted)
                    .multilineTextAlignment(.leading)
                    .lineLimit(3)
                Spacer(minLength: 0)
                Text(item.style).font(.caption2).foregroundColor(Theme.accent)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 128, alignment: .topLeading)
            .padding(12)
            .background(Theme.card).cornerRadius(14)
            .overlay(RoundedRectangle(cornerRadius: 14)
                .stroke(Theme.cardBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func caseDetail(_ item: CaseTemplate) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        Text(item.category).font(.caption).fontWeight(.bold)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Theme.accent.opacity(0.18))
                            .foregroundColor(Theme.accent)
                            .clipShape(Capsule())
                        Text(item.style).font(.caption)
                            .foregroundColor(Theme.muted)
                        Spacer()
                    }
                    Text(item.desc).font(.body)
                        .foregroundColor(.white.opacity(0.92))
                    Text("照着做的想法").font(.headline).foregroundColor(.white)
                    Text(item.idea)
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.9))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12).background(Theme.card).cornerRadius(14)
                        .overlay(RoundedRectangle(cornerRadius: 14)
                            .stroke(Theme.cardBorder, lineWidth: 1))
                    PrimaryButton(title: "让 Agent 照着做",
                                  icon: "sparkles") {
                        detailCase = nil
                        if let ratio = item.suggestedAspect {
                            store.composerAspect = ratio
                        }
                        store.pendingAssistantInput = item.idea
                        onClose?()
                    }
                    Button {
                        guard let wf = store.allWorkflows.first(where: {
                            $0.id == item.workflowID
                        }) else {
                            notice = "同款工作流不存在了"
                            return
                        }
                        if let ratio = item.suggestedAspect {
                            store.composerAspect = ratio
                        }
                        let project = store.applyWorkflowToNewProject(
                            template: wf, name: item.name)
                        detailCase = nil
                        openCanvas(project.id)
                    } label: {
                        Label("导入同款画布（新建项目）",
                              systemImage: "square.and.arrow.down")
                            .fontWeight(.semibold)
                    }
                    .foregroundColor(Theme.accent)
                    Text("照着做会把想法填进助手输入框，先聊方案再建项目；导入同款画布直接按案例的工作流建好节点组，改提示词就能跑。")
                        .font(.caption).foregroundColor(Theme.muted)
                }
                .padding(16)
                .padding(.bottom, 32)
            }
            .background(Theme.bg)
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { detailCase = nil }
                }
            }
        }
    }
}

// MARK: - Create / paste-import sheets

private struct SkillEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    var onSave: (SkillDef) -> Void
    @State private var name = ""
    @State private var category = SkillCatalog.customCategory
    @State private var desc = ""
    @State private var tagsText = ""
    @State private var prompt = ""

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("基本") {
                    TextField("技能名，如「我的钩子写法」", text: $name)
                    Picker("分类", selection: $category) {
                        ForEach(SkillCatalog.categories
                                + [SkillCatalog.customCategory],
                                id: \.self) { cat in
                            Text(cat).tag(cat)
                        }
                    }
                    TextField("一句话说明", text: $desc)
                    TextField("标签（逗号分隔，可选）", text: $tagsText)
                        .autocapitalization(.none)
                }
                Section("技能提示词（助手按它工作）") {
                    TextEditor(text: $prompt)
                        .frame(minHeight: 160)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .keyboardDoneToolbar()
            .navigationTitle("新建技能")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") {
                        let slug = SkillStore.slug(name)
                        let id = slug.isEmpty
                            ? "custom-\(UUID().uuidString.prefix(8).lowercased())"
                            : slug
                        onSave(SkillDef(
                            id: id,
                            name: name.trimmingCharacters(in: .whitespaces),
                            category: category,
                            desc: desc.trimmingCharacters(in: .whitespaces),
                            systemPrompt: prompt.trimmingCharacters(
                                in: .whitespacesAndNewlines),
                            tags: tagsText
                                .components(separatedBy: ",")
                                .map { $0.trimmingCharacters(in: .whitespaces) }
                                .filter { !$0.isEmpty },
                            builtin: false))
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                }
            }
        }
    }
}

private struct SkillPasteImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    /// Returns false when the text has no usable skill prompt.
    var onImport: (String) -> Bool
    @State private var text = ""
    @State private var error: String? = nil

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("粘贴 SKILL.md 全文（带 --- frontmatter 的 name/description，或以 # 标题开头），正文就是技能提示词。手机版只导入提示词：桌面版的 ZIP 技能包、GitHub 导入和技能脚本在手机上不运行。")
                    .font(.caption).foregroundColor(Theme.muted)
                TextEditor(text: $text)
                    .frame(minHeight: 240)
                    .padding(8)
                    .background(Theme.card).cornerRadius(12)
                    .overlay(RoundedRectangle(cornerRadius: 12)
                        .stroke(Theme.cardBorder, lineWidth: 1))
                if let error {
                    Text(error).font(.subheadline).foregroundColor(.red)
                }
                PrimaryButton(title: "导入技能",
                              icon: "square.and.arrow.down") {
                    if onImport(text) {
                        dismiss()
                    } else {
                        error = "没解析出技能提示词，检查一下内容再试"
                    }
                }
                Spacer()
            }
            .padding(16)
            .background(Theme.bg)
            .keyboardDoneToolbar()
            .navigationTitle("粘贴导入技能")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}
