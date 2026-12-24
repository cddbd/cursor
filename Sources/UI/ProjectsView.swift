import SwiftUI
import UIKit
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
    @State private var syncingIDs: Set<UUID> = []
    @State private var conflictProjectID: UUID? = nil
    @State private var pullTargetID: UUID? = nil
    @State private var searchText = ""
    @State private var sortMode = "updated"
    @State private var noticeTask: Task<Void, Never>? = nil

    private var visibleProjects: [Project] {
        let query = searchText.trimmingCharacters(
            in: .whitespacesAndNewlines)
        let filtered = query.isEmpty ? store.projects
            : store.projects.filter {
                $0.name.localizedCaseInsensitiveContains(query)
            }
        switch sortMode {
        case "name":
            return filtered.sorted {
                $0.name.localizedStandardCompare($1.name)
                    == .orderedAscending
            }
        case "nodes":
            return filtered.sorted { $0.nodes.count > $1.nodes.count }
        default:
            return filtered.sorted { $0.updatedAt > $1.updatedAt }
        }
    }

    private func showNotice(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled { notice = nil }
        }
    }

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
            } else if visibleProjects.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.largeTitle).foregroundColor(Theme.muted)
                    Text("没有匹配「\(searchText)」的项目")
                        .foregroundColor(Theme.muted)
                }
                .padding(.top, 120)
                .frame(maxWidth: .infinity)
            } else {
                LazyVGrid(columns: cols, spacing: 14) {
                    ForEach(visibleProjects) { project in
                        card(project)
                    }
                }
                .padding(16)
                .padding(.bottom, 88)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneToolbar()
        .searchable(text: $searchText, prompt: "搜索项目")
        .background(Theme.bg)
        .navigationTitle("项目")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Menu {
                    Picker("排序", selection: $sortMode) {
                        Text("最近更新").tag("updated")
                        Text("名称").tag("name")
                        Text("节点最多").tag("nodes")
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .foregroundColor(Theme.accent)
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
                    showNotice("已导入\(imported.kind)「\(imported.project.name)」"
                        + "（\(imported.project.nodes.count) 个节点"
                        + (imported.restoredFiles > 0
                           ? "，恢复 \(imported.restoredFiles) 个素材" : "")
                        + "）"
                        + (imported.warnings.isEmpty ? ""
                           : "；" + imported.warnings
                               .joined(separator: "；")))
                    openProject(imported.project.id)
                } catch {
                    showNotice("导入失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
                }
            case .failure(let error):
                showNotice("导入失败：\(error.localizedDescription)")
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
            .disabled(renameText.trimmingCharacters(
                in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog(
            "同步冲突：本机和云端都改过，保留哪边？",
            isPresented: Binding(
                get: { conflictProjectID != nil },
                set: { if !$0 { conflictProjectID = nil } }),
            titleVisibility: .visible) {
            Button("保留本机（覆盖云端）") {
                if let id = conflictProjectID,
                   let target = store.project(id: id) {
                    resolve(target, keepLocal: true)
                }
                conflictProjectID = nil
            }
            Button("保留云端（覆盖本机）", role: .destructive) {
                if let id = conflictProjectID,
                   let target = store.project(id: id) {
                    resolve(target, keepLocal: false)
                }
                conflictProjectID = nil
            }
            Button("先不处理", role: .cancel) { conflictProjectID = nil }
        } message: {
            Text("「\(conflictProjectID.flatMap { store.project(id: $0)?.name } ?? "")」两边都有新修改，"
                 + "选一边保留，另一边会被覆盖。")
        }
        .confirmationDialog(
            "从云端拉取会覆盖本机这个项目，继续？",
            isPresented: Binding(
                get: { pullTargetID != nil },
                set: { if !$0 { pullTargetID = nil } }),
            titleVisibility: .visible) {
            Button("拉取并覆盖本机", role: .destructive) {
                if let id = pullTargetID,
                   let target = store.project(id: id) {
                    resolve(target, keepLocal: false)
                }
                pullTargetID = nil
            }
            Button("取消", role: .cancel) { pullTargetID = nil }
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
        syncingIDs.insert(project.id)
        Task {
            do {
                let outcome = try await store.syncProject(id: project.id)
                if case .conflict = outcome {
                    conflictProjectID = project.id
                } else {
                    showNotice("「\(project.name)」\(outcome.summary)")
                }
            } catch {
                showNotice("同步失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
            }
            syncingIDs.remove(project.id)
        }
    }

    private func resolve(_ project: Project, keepLocal: Bool) {
        syncingIDs.insert(project.id)
        Task {
            do {
                let outcome = try await store.resolveSyncConflict(
                    id: project.id, keepLocal: keepLocal)
                showNotice("「\(project.name)」\(outcome.summary)")
            } catch {
                showNotice("同步失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
            }
            syncingIDs.remove(project.id)
        }
    }

    private func export(_ project: Project, format: String) {
        do {
            store.pendingShareURL = try store.exportProjectToFile(
                projectID: project.id, format: format)
        } catch {
            showNotice("导出失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
        }
    }

    private func updatedText(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.unitsStyle = .short
        // Future timestamps (clock skew / imported) read as just now.
        return f.localizedString(for: min(date, Date()),
                                 relativeTo: Date())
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
                        } else if phase.error != nil {
                            Image(systemName: "photo.badge.exclamationmark")
                                .foregroundColor(Theme.muted)
                        } else {
                            ProgressView().tint(Theme.muted)
                        }
                    }
                } else if let file = project.coverFile,
                          let image = UIImage(contentsOfFile:
                              store.refsDir.appendingPathComponent(
                                  (file as NSString).lastPathComponent).path) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "clapperboard")
                        .font(.title).foregroundColor(Theme.accent.opacity(0.8))
                }
            }
            .frame(height: 110).clipped()
            VStack(alignment: .leading, spacing: 4) {
                Text(project.name).font(.subheadline).fontWeight(.semibold)
                    .lineLimit(1).foregroundColor(.white)
                Text("\(project.nodes.count) 个节点 · \(project.nodes.filter { $0.hasResult }.count) 已生成")
                    .font(.caption).foregroundColor(Theme.muted).lineLimit(1)
                Text(updatedText(project.updatedAt) + "更新")
                    .font(.caption2).foregroundColor(Theme.muted).lineLimit(1)
                if store.backendConfigured {
                    Text(syncingIDs.contains(project.id)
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
            Button {
                store.duplicateProject(id: project.id)
                showNotice("已复制「\(project.name)」")
            } label: {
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
                    Button { pullTargetID = project.id } label: {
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
