import SwiftUI

struct ProjectsView: View {
    @EnvironmentObject var store: AppStore
    var openProject: (UUID) -> Void
    var goAssistant: () -> Void
    @State private var showNew = false
    @State private var newName = ""
    @State private var renameTarget: Project? = nil
    @State private var renameText = ""
    @State private var deleteTarget: Project? = nil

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
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { newName = ""; showNew = true } label: {
                    Image(systemName: "plus.circle.fill").font(.title3)
                }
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
            Button(role: .destructive) { deleteTarget = project } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }
}
