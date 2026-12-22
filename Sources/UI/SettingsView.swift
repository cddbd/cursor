import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @State private var testing = false
    @State private var testResult: String? = nil
    @State private var showCrash = false

    private var versionText: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "BeefTV \(v) (\(b))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("模型服务") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Base URL").font(.caption).foregroundColor(Theme.muted)
                        TextField("https://muse.7myz.cn/v1", text: $store.baseURL)
                            .autocapitalization(.none).autocorrectionDisabled()
                            .keyboardType(.URL).submitLabel(.done)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("API Key（只存本机钥匙串）").font(.caption).foregroundColor(Theme.muted)
                        SecureField("填一次即可", text: $store.apiKey)
                            .autocapitalization(.none).autocorrectionDisabled()
                            .submitLabel(.done)
                    }
                    Button {
                        testConnection()
                    } label: {
                        HStack {
                            if testing { ProgressView() }
                            Label(testing ? "测试中…" : "测试连接", systemImage: "antenna.radiowaves.left.and.right")
                        }
                    }
                    .disabled(testing)
                    if let testResult {
                        Text(testResult).font(.subheadline)
                            .foregroundColor(testResult.hasPrefix("连接成功") ? .green : .red)
                    }
                }
                Section {
                    modelRow("文字 / 助手", $store.textModel)
                    modelRow("生图", $store.imageModel)
                    modelRow("生视频", $store.videoModel)
                    modelRow("配音", $store.audioModel,
                             placeholder: "未配置则用本机语音")
                } header: {
                    Text("模型")
                } footer: {
                    Text("配音模型留空时，音频节点用本机语音合成（离线）。填了模型名才走远程 /audio/speech。")
                }
                Section("数据") {
                    HStack {
                        Text("项目"); Spacer()
                        Text("\(store.projects.count)").foregroundColor(Theme.muted)
                    }
                    HStack {
                        Text("已生成素材"); Spacer()
                        Text("\(store.projects.flatMap { $0.nodes }.filter { $0.resultURL != nil || $0.audioFile != nil }.count)")
                            .foregroundColor(Theme.muted)
                    }
                }
                Section("关于") {
                    HStack { Text("版本"); Spacer(); Text(versionText).foregroundColor(Theme.muted) }
                    Button { showCrash = true } label: {
                        Label(CrashReporter.lastCrash == nil ? "崩溃报告（无）" : "查看上次崩溃报告",
                              systemImage: "ladybug")
                    }
                }
                // 底部留白：最后一行能滚到悬浮 Tab 栏上方，不被挡住
                Section {
                    Color.clear.frame(height: 72)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .keyboardDoneToolbar()
            .navigationTitle("我的")
            .sheet(isPresented: $showCrash) {
                NavigationStack {
                    ScrollView {
                        Text(CrashReporter.lastCrash ?? "没有崩溃记录。")
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    }
                    .navigationTitle("崩溃报告")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        if CrashReporter.lastCrash != nil {
                            ToolbarItem(placement: .destructiveAction) {
                                Button("清除") { CrashReporter.clear(); showCrash = false }
                            }
                        }
                    }
                }
            }
        }
    }

    private func modelRow(_ label: String, _ binding: Binding<String>,
                          placeholder: String = "") -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField(placeholder, text: binding)
                .multilineTextAlignment(.trailing)
                .autocapitalization(.none).autocorrectionDisabled()
                .submitLabel(.done)
                .foregroundColor(Theme.muted)
        }
    }

    private func testConnection() {
        testing = true; testResult = nil
        Task {
            do {
                let models = try await store.api.models()
                testResult = "连接成功，可用模型：\(models.joined(separator: "、"))"
            } catch {
                testResult = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            testing = false
        }
    }
}
