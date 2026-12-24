import SwiftUI

@main
struct BeefTVApp: App {
    @StateObject private var store: AppStore
    @Environment(\.scenePhase) private var scenePhase
    init() {
        // Crash handler first, so a crash during store load is
        // still reported on next launch.
        CrashReporter.install()
        _store = StateObject(wrappedValue: AppStore())
    }
    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .onChange(of: scenePhase) { phase in
                    if phase == .background || phase == .inactive {
                        store.flushSave()
                    }
                }
        }
    }
}

/// 打开 App 直接进助手；画布不是顶级页签，只在打开某个项目后出现。
struct RootView: View {
    @EnvironmentObject var store: AppStore
    @State private var tab = 0   // 0 助手（默认） 1 项目 2 资产 3 我的
    @State private var assistantPath: [UUID] = []
    @State private var projectPath: [UUID] = []

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack(path: $assistantPath) {
                AssistantView(openProject: { id in
                    store.currentProjectID = id
                    if assistantPath.last != id {
                        assistantPath.append(id)
                    }
                })
                .navigationDestination(for: UUID.self) { id in
                    CanvasView(projectID: id, goAssistant: goAssistant)
                }
            }
            .tabItem { Label("助手", systemImage: "sparkles") }.tag(0)

            NavigationStack(path: $projectPath) {
                ProjectsView(
                    openProject: { id in
                        store.currentProjectID = id
                        if projectPath.last != id {
                            projectPath.append(id)
                        }
                    },
                    goAssistant: goAssistant)
                .navigationDestination(for: UUID.self) { id in
                    CanvasView(projectID: id, goAssistant: goAssistant)
                }
            }
            .tabItem { Label("项目", systemImage: "folder") }.tag(1)

            AssetsView(openProject: { id in
                store.currentProjectID = id
                projectPath = [id]
                tab = 1
            })
                .tabItem { Label("资产", systemImage: "photo.on.rectangle.angled") }.tag(2)
            SettingsView()
                .tabItem { Label("我的", systemImage: "person.crop.circle") }.tag(3)
        }
        .background(Theme.bg)
        .onChange(of: store.pendingAssistantInput) { pending in
            // 案例「让 Agent 照着做」from any tab: land on the
            // assistant composer (AssistantView consumes the text).
            if pending != nil {
                assistantPath = []
                tab = 0
            }
        }
        .onChange(of: store.pendingOpenProjectID) { projectID in
            // 导入同款画布 / 应用工作流 from a tab without a path.
            if let projectID {
                if store.project(id: projectID) != nil {
                    store.currentProjectID = projectID
                    projectPath = [projectID]
                    tab = 1
                }
                store.pendingOpenProjectID = nil
            }
        }
        .onChange(of: store.projects.map { $0.id }) { ids in
            // Deleted projects must not linger in navigation paths.
            let alive = Set(ids)
            assistantPath = assistantPath.filter { alive.contains($0) }
            projectPath = projectPath.filter { alive.contains($0) }
        }
        .sheet(item: Binding(
            get: { store.pendingShareURL.map { ShareItem(url: $0) } },
            set: { if $0 == nil { store.pendingShareURL = nil } })) { item in
            ShareSheet(items: [item.url])
        }
    }

    private struct ShareItem: Identifiable {
        var url: URL
        var id: String { url.absoluteString }
    }

    private func goAssistant() {
        assistantPath = []
        projectPath = []
        tab = 0
    }
}
