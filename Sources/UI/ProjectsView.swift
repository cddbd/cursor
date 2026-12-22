import SwiftUI
import UniformTypeIdentifiers

struct ProjectsView: View {
    @EnvironmentObject var store: AppStore
    var openProject: (UUID) -> Void
    var goAssistant: () -> Void
    @State private var showNew = false
    @State private var newName = ""
    @State private var renameTarget: Project? = nil
    @State private var renameText = ""
    @State private var deleteTarget: Project? = nil
    @State private var showImporter = false
    @State private var notice: String? = nil
    @State private var showSkills = false
    @State private var syncingID: UUID? = nil
    @State private var conflictProject: Project? = nil
    @State private var pullTarget: Project? = nil

    private let cols = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    var body: some View {
        ScrollView {
            if store.projects.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "film.stack").font(.largeTitle).foregroundColor(Theme.muted)
                    Text("还没有项目").font(.headline)
                    Text("去助手一句话生成一个短剧项目\n或者点右上角手动新建")
                        .multilineTextAlignment(.center)
                        .font(.subheadline).foregroundColor(Theme.muted)
                    Button { goAssistant() } label: {
                        Label("去助手创建", systemImage: "sparkles")
                            .fontWeight(.semibold)
                            .padding(.horizontal, 18).padding(.vertical, 11)
                            .background(Theme.accent).foregroundColor(.white)
                            .cornerRadius(13)
                    }
                }
                .padding(.top, 120)
                .frame(maxWidth: .infinity)
            } else {
                LazyVGrid(columns: cols, spacing: 14) {
                    ForEach(store.projects) { project in
                        card(project)
                    }
                }
                .padding(16)
                .padding(.bottom, 88)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.bg)
        .navigationTitle("项目")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button { showSkills = true } label: {
                    Label("技能", systemImage: "graduationcap")
                        .font(.subheadline).fontWeight(.semibold)
                }
                .foregroundColor(Theme.accent)
                Button { showImporter = true } label: {
                    Label("导入", systemImage: "square.and.arrow.down")
                        .font(.subheadline).fontWeight(.semibold)
                }
                .foregroundColor(Theme.accent)
                Button { newName = ""; showNew = true } label: {
                    Image(systemName: "plus.circle.fill").font(.title3)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let notice {
                Text(notice).font(.subheadline).foregroundColor(.white)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Theme.card).cornerRadius(12)
                    .overlay(RoundedRectangle(cornerRadius: 12)
                        .stroke(Theme.cardBorder, lineWidth: 1))
                    .padding(.bottom, 96).padding(.horizontal, 16)
            }
        }
        .sheet(isPresented: $showSkills) {
            NavigationStack {
                SkillsView(openProject: openProject,
                           onClose: { showSkills = false })
                    .environmentObject(store)
            }
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [.json, .zip],
                      allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                do {
                    let imported = try store.importProjectFile(url: url)
                    notice = "已导入\(imported.kind)「\(imported.project.name)」"
                        + "（\(imported.project.nodes.count) 个节点"
                        + (imported.restoredFiles > 0
                           ? "，恢复 \(imported.restoredFiles) 个素材" : "")
                        + "）"
                    openProject(imported.project.id)
                } catch {
                    notice = "导入失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
                }
            case .failure(let error):
                notice = "导入失败：\(error.localizedDescription)"
            }
        }
        .alert("新建项目", isPresented: $showNew) {
            TextField("项目名", text: $newName)
            Button("取消", role: .cancel) {}
            Button("创建并打开画布") {
                let project = store.addProject(name: newName)
                openProject(project.id)
            }
        }
        .alert("重命名", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } })) {
            TextField("项目名", text: $renameText)
            Button("取消", role: .cancel) { renameTarget = nil }
            Button("保存") {
                if let t = renameTarget { store.renameProject(id: t.id, name: renameText) }
                renameTarget = nil
            }
        }
        .confirmationDialog(
            "同步冲突：本机和云端都改过，保留哪边？",
            isPresented: Binding(
                get: { conflictProject != nil },
                set: { if !$0 { conflictProject = nil } }),
            titleVisibility: .visible) {
            Button("保留本机（覆盖云端）") {
                if let target = conflictProject {
                    resolve(target, keepLocal: true)
                }
                conflictProject = nil
            }
            Button("保留云端（覆盖本机）", role: .destructive) {
                if let target = conflictProject {
                    resolve(target, keepLocal: false)
                }
                conflictProject = nil
            }
            Button("先不处理", role: .cancel) { conflictProject = nil }
        } message: {
            Text("「\(conflictProject?.name ?? "")」两边都有新修改，"
                 + "选一边保留，另一边会被覆盖。")
        }
        .confirmationDialog(
            "从云端拉取会覆盖本机这个项目，继续？",
            isPresented: Binding(
                get: { pullTarget != nil },
                set: { if !$0 { pullTarget = nil } }),
            titleVisibility: .visible) {
            Button("拉取并覆盖本机", role: .destructive) {
                if let target = pullTarget {
                    resolve(target, keepLocal: false)
                }
                pullTarget = nil
            }
            Button("取消", role: .cancel) { pullTarget = nil }
        }
        .confirmationDialog("删除这个项目？节点和连线会一起删掉，已生成的素材链接也会失去。",
                            isPresented: Binding(
                                get: { deleteTarget != nil },
                                set: { if !$0 { deleteTarget = nil } }),
                            titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let t = deleteTarget { store.deleteProject(id: t.id) }
                deleteTarget = nil
            }
            Button("取消", role: .cancel) { deleteTarget = nil }
        }
    }

    private func sync(_ project: Project) {
        syncingID = project.id
        Task {
            do {
                let outcome = try await store.syncProject(id: project.id)
                if case .conflict = outcome {
                    conflictProject = project
                } else {
                    notice = "「\(project.name)」\(outcome.summary)"
                }
            } catch {
                notice = "同步失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            }
            syncingID = nil
        }
    }

    private func resolve(_ project: Project, keepLocal: Bool) {
        syncingID = project.id
        Task {
            do {
                let outcome = try await store.resolveSyncConflict(
                    id: project.id, keepLocal: keepLocal)
                notice = "「\(project.name)」\(outcome.summary)"
            } catch {
                notice = "同步失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            }
            syncingID = nil
        }
    }

    private func export(_ project: Project, format: String) {
        do {
            store.pendingShareURL = try store.exportProjectToFile(
                projectID: project.id, format: format)
        } catch {
            notice = "导出失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
        }
    }

    private func updatedText(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: Date())
    }

    private func card(_ project: Project) -> some View {
        let isCurrent = store.currentProject?.id == project.id
        return VStack(alignment: .leading, spacing: 0) {
            ZStack {
                Rectangle().fill(Theme.card)
                if let cover = project.coverURL, let url = URL(string: cover) {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            Image(systemName: "photo").foregroundColor(Theme.muted)
                        }
                    }
                } else {
                    Image(systemName: "clapperboard")
                        .font(.title).foregroundColor(Theme.accent.opacity(0.8))
                }
            }
            .frame(height: 110).clipped()
            VStack(alignment: .leading, spacing: 4) {
                Text(project.name).font(.subheadline).fontWeight(.semibold)
                    .lineLimit(1).foregroundColor(.white)
                Text("\(project.nodes.count) 个节点 · \(project.nodes.filter { $0.status == .done }.count) 已生成")
                    .font(.caption).foregroundColor(Theme.muted).lineLimit(1)
                Text(updatedText(project.updatedAt) + "更新")
                    .font(.caption2).foregroundColor(Theme.muted).lineLimit(1)
                if store.backendConfigured {
                    Text(syncingID == project.id
                         ? "同步中…"
                         : store.syncStatusText(for: project))
                        .font(.caption2).foregroundColor(Theme.muted)
                        .lineLimit(1)
                }
                if isCurrent {
                    Text("当前项目").font(.caption2).fontWeight(.bold).foregroundColor(Theme.accent)
                }
            }
            .padding(10)
        }
        .background(Theme.card)
        .cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16)
            .stroke(isCurrent ? Theme.accent : Theme.cardBorder, lineWidth: isCurrent ? 1.5 : 1))
        .onTapGesture { openProject(project.id) }
        .contextMenu {
            Button { openProject(project.id) } label: {
                Label("打开画布", systemImage: "square.grid.3x3")
            }
            Button { renameTarget = project; renameText = project.name } label: {
                Label("重命名", systemImage: "pencil")
            }
            Button { store.duplicateProject(id: project.id) } label: {
                Label("复制项目", systemImage: "plus.square.on.square")
            }
            Menu {
                Button { export(project, format: "zip") } label: {
                    Label("工程包 .zip（含素材）", systemImage: "shippingbox")
                }
                Button { export(project, format: "json") } label: {
                    Label(".beeftv.json", systemImage: "doc.text")
                }
                Button { export(project, format: "desktop") } label: {
                    Label("桌面画布 JSON", systemImage: "desktopcomputer")
                }
            } label: {
                Label("导出 / 分享", systemImage: "square.and.arrow.up")
            }
            if store.backendConfigured {
                Menu {
                    Button { sync(project) } label: {
                        Label("立即同步（自动判断推/拉）",
                              systemImage: "arrow.triangle.2.circlepath")
                    }
                    Button { resolve(project, keepLocal: true) } label: {
                        Label("推送到云端（覆盖云端）",
                              systemImage: "icloud.and.arrow.up")
                    }
                    Button { pullTarget = project } label: {
                        Label("从云端拉取（覆盖本机）",
                              systemImage: "icloud.and.arrow.down")
                    }
                } label: {
                    Label("云同步 · \(store.syncStatusText(for: project))",
                          systemImage: "icloud")
                }
            }
            Button(role: .destructive) { deleteTarget = project } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }
}
