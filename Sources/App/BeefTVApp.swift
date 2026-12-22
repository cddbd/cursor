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

struct RootView: View {
    @EnvironmentObject var store: AppStore
    @State private var tab = 0
    var body: some View {
        TabView(selection: $tab) {
            ProjectsView(openCanvas: { tab = 1 })
                .tabItem { Label("项目", systemImage: "folder") }.tag(0)
            CanvasView()
                .tabItem { Label("画布", systemImage: "square.grid.3x3") }.tag(1)
            AssistantView(openCanvas: { tab = 1 })
                .tabItem { Label("助手", systemImage: "sparkles") }.tag(2)
            AssetsView()
                .tabItem { Label("资产", systemImage: "photo.on.rectangle.angled") }.tag(3)
            SettingsView()
                .tabItem { Label("我的", systemImage: "person.crop.circle") }.tag(4)
        }
        .background(Theme.bg)
    }
}
