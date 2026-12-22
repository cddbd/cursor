import SwiftUI

@main
struct BeefTVApp: App {
    @StateObject private var store = AppStore()
    init() { CrashReporter.install() }
    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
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
                    assistantPath.append(id)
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
                        projectPath.append(id)
                    },
                    goAssistant: goAssistant)
                .navigationDestination(for: UUID.self) { id in
                    CanvasView(projectID: id, goAssistant: goAssistant)
                }
            }
            .tabItem { Label("项目", systemImage: "folder") }.tag(1)

            AssetsView()
                .tabItem { Label("资产", systemImage: "photo.on.rectangle.angled") }.tag(2)
            SettingsView()
                .tabItem { Label("我的", systemImage: "person.crop.circle") }.tag(3)
        }
        .background(Theme.bg)
    }

    private func goAssistant() {
        assistantPath = []
        projectPath = []
        tab = 0
    }
}
