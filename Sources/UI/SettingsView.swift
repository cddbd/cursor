import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @State private var testing = false
    @State private var testResult: String? = nil
    @State private var showCrash = false
    @State private var editingChannel: ModelChannel? = nil
    @State private var deleteChannelTarget: ModelChannel? = nil
    @State private var crashText: String? = nil

    private var versionText: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "BeefTV \(v) (\(b))"
    }

    private var assetCount: Int {
        var total = 0
        for project in store.projects {
            for node in project.nodes {
                total += node.allResultURLs.count
                if node.localResultFile != nil { total += 1 }
                if node.audioFile != nil { total += 1 }
            }
        }
        return total
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(store.channels) { channel in
                        HStack(spacing: 10) {
                            Image(systemName: channel.id == store.activeChannelID
                                  ? "checkmark.circle.fill" : "circle")
                                .foregroundColor(channel.id == store.activeChannelID
                                                 ? Theme.accent : Theme.muted)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(channel.name)
                                    .fontWeight(channel.id == store.activeChannelID
                                                ? .semibold : .regular)
                                Text(channel.baseURL.isEmpty
                                     ? "未填 Base URL" : channel.baseURL)
                                    .font(.caption).foregroundColor(Theme.muted)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if !channel.enabled {
                                Text("已停用").font(.caption)
                                    .foregroundColor(Theme.muted)
                            }
                            Text(ModelChannel.protocolLabel(channel.protocolKind))
                                .font(.caption).foregroundColor(Theme.muted)
                            Button {
                                editingChannel = channel
                            } label: {
                                Image(systemName: "pencil")
                            }
                            .buttonStyle(.borderless)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if channel.enabled {
                                store.switchChannel(id: channel.id)
                                testResult = nil
                            } else {
                                testResult = "「\(channel.name)」已停用，先点铅笔启用再切换"
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            if store.channels.count > 1 {
                                Button(role: .destructive) {
                                    deleteChannelTarget = channel
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                    Menu {
                        ForEach(ChannelPresets.all) { preset in
                            Button {
                                // Draft only: cancelling the editor
                                // must not leave an orphan channel.
                                editingChannel = preset.makeChannel()
                            } label: {
                                Text(preset.note.isEmpty
                                     ? preset.name
                                     : "\(preset.name) — \(preset.note)")
                            }
                        }
                    } label: {
                        Label("添加渠道", systemImage: "plus.circle")
                    }
                } header: {
                    Text("渠道")
                } footer: {
                    if let active = store.activeChannel,
                       active.protocolKind != "openai" {
                        Text("当前渠道是 \(ModelChannel.protocolLabel(active.protocolKind)) 协议：文本对话可用，助手工具需 OpenAI 兼容渠道。点渠道行切换，点铅笔编辑模型、价格表和 Key（Key 只存本机钥匙串）。")
                    } else {
                        Text("点渠道行切换当前渠道，点铅笔编辑模型、价格表和 Key（Key 只存本机钥匙串，不进渠道配置）。助手工具需 OpenAI 兼容渠道。")
                    }
                }
                Section("当前渠道 · \(store.activeChannel?.name ?? "")") {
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
                Section("创作") {
                    NavigationLink {
                        SkillsView()
                            .environmentObject(store)
                    } label: {
                        Label("技能 · 工作流 · 案例库",
                              systemImage: "graduationcap")
                    }
                    HStack {
                        Text("当前技能"); Spacer()
                        Text(store.activeSkill?.name ?? "未设置")
                            .foregroundColor(Theme.muted)
                    }
                    HStack {
                        Text("我的技能 / 模板"); Spacer()
                        Text("\(store.customSkills.count) / \(store.customWorkflows.count)")
                            .foregroundColor(Theme.muted)
                    }
                }
                BackendSettingsSections()
                Section("数据") {
                    HStack {
                        Text("项目"); Spacer()
                        Text("\(store.projects.count)").foregroundColor(Theme.muted)
                    }
                    HStack {
                        Text("已生成素材"); Spacer()
                        Text("\(assetCount)")
                            .foregroundColor(Theme.muted)
                    }
                    if let saveError = store.lastSaveError {
                        Text(saveError).font(.caption)
                            .foregroundColor(.red)
                    }
                }
                Section("关于") {
                    HStack { Text("版本"); Spacer(); Text(versionText).foregroundColor(Theme.muted) }
                    Button {
                        crashText = CrashReporter.lastCrash
                        showCrash = true
                    } label: {
                        Label("崩溃报告", systemImage: "ladybug")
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
            .onChange(of: store.baseURL) { _ in testResult = nil }
            .onChange(of: store.apiKey) { _ in testResult = nil }
            .navigationTitle("我的")
            .sheet(item: $editingChannel) { channel in
                ChannelEditorView(channel: channel)
                    .environmentObject(store)
            }
            .confirmationDialog(
                "删除渠道「\(deleteChannelTarget?.name ?? "")」？它存的 Key 也会一起删掉。",
                isPresented: Binding(
                    get: { deleteChannelTarget != nil },
                    set: { if !$0 { deleteChannelTarget = nil } }),
                titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    if let target = deleteChannelTarget {
                        store.deleteChannel(id: target.id)
                    }
                    deleteChannelTarget = nil
                }
                Button("取消", role: .cancel) {
                    deleteChannelTarget = nil
                }
            }
            .sheet(isPresented: $showCrash) {
                NavigationStack {
                    ScrollView {
                        Text(crashText ?? "没有崩溃记录。（只记录系统异常，Swift 致命错误/信号崩溃不会生成报告）")
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    }
                    .navigationTitle("崩溃报告")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        if let crashText {
                            ToolbarItemGroup(placement: .confirmationAction) {
                                ShareLink(item: crashText) {
                                    Label("分享", systemImage: "square.and.arrow.up")
                                }
                                Button("清除", role: .destructive) {
                                    CrashReporter.clear()
                                    self.crashText = nil
                                    showCrash = false
                                }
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
                testResult = models.isEmpty
                    ? "连接成功，但渠道没返回模型列表"
                    : "连接成功，可用模型：\(models.prefix(20).joined(separator: "、"))"
                        + (models.count > 20 ? " 等 \(models.count) 个" : "")
            } catch {
                testResult = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            testing = false
        }
    }
}


/// Channel editor sheet: name / base URL / key / protocol, four model
/// slots with fetch-and-assign, price table rows, test connection.
/// The key is loaded from / saved to the Keychain only.
struct ChannelEditorView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    var channel: ModelChannel

    @State private var name = ""
    @State private var baseURL = ""
    @State private var key = ""
    @State private var protocolKind = "openai"
    @State private var textModel = ""
    @State private var imageModel = ""
    @State private var videoModel = ""
    @State private var audioModel = ""
    @State private var enabled = true
    @State private var prices: [ModelPrice] = []
    @State private var loaded = false
    @State private var fetchedModels: [String] = []
    @State private var fetching = false
    @State private var fetchResult: String? = nil
    @State private var showDelete = false

    var body: some View {
        NavigationStack {
            Form {
                Section("基本") {
                    labeledField("名称", text: $name, placeholder: "渠道名")
                    labeledField("Base URL", text: $baseURL,
                                 placeholder: "https://…/v1", url: true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("API Key（只存本机钥匙串）")
                            .font(.caption).foregroundColor(Theme.muted)
                        SecureField("填一次即可", text: $key)
                            .autocapitalization(.none)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                    }
                    Picker("协议", selection: $protocolKind) {
                        ForEach(ModelChannel.protocols, id: \.self) { kind in
                            Text(ModelChannel.protocolLabel(kind)).tag(kind)
                        }
                    }
                    if protocolKind != "openai" {
                        Text("助手工具需 OpenAI 兼容渠道；此渠道文本对话走原生协议，生图/生视频仍按 OpenAI 形状请求。")
                            .font(.caption).foregroundColor(Theme.muted)
                    }
                    Toggle("启用", isOn: $enabled)
                    if channel.id != store.activeChannelID && enabled {
                        Button {
                            save()
                            store.switchChannel(id: channel.id)
                            dismiss()
                        } label: {
                            Label("保存并设为当前渠道",
                                  systemImage: "checkmark.circle")
                        }
                    }
                }
                Section {
                    modelAssignRow("文字 / 助手", binding: $textModel)
                    modelAssignRow("生图", binding: $imageModel)
                    modelAssignRow("生视频", binding: $videoModel)
                    modelAssignRow("配音", binding: $audioModel,
                                   placeholder: "未配置则用本机语音")
                    Button {
                        fetchModels()
                    } label: {
                        HStack {
                            if fetching { ProgressView() }
                            Label(fetching ? "拉取中…" : "拉取模型列表 / 测试连接",
                                  systemImage: "antenna.radiowaves.left.and.right")
                        }
                    }
                    .disabled(fetching)
                    if let fetchResult {
                        Text(fetchResult).font(.subheadline)
                            .foregroundColor(fetchResult.hasPrefix("连接成功")
                                             ? .green : .red)
                    }
                } header: {
                    Text("模型")
                } footer: {
                    Text(fetchedModels.isEmpty
                         ? "拉取模型列表后，每行右侧可从列表里选模型填入。"
                         : "已拉取 \(fetchedModels.count) 个模型，点每行右侧箭头选填。")
                }
                Section {
                    ForEach($prices) { $price in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Picker("类型", selection: $price.kind) {
                                    ForEach(ModelPrice.kinds, id: \.self) { kind in
                                        Text(ModelPrice.kindLabel(kind)).tag(kind)
                                    }
                                }
                                .pickerStyle(.segmented)
                                Button(role: .destructive) {
                                    prices.removeAll(where: { $0.id == price.id })
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                            TextField("模型名（留空 = 该类型通用）",
                                      text: $price.model)
                                .autocapitalization(.none)
                                .autocorrectionDisabled()
                                .submitLabel(.done)
                            HStack(spacing: 10) {
                                TextField("单价", value: $price.unitPrice,
                                          format: .number)
                                    .keyboardType(.decimalPad)
                                    .frame(maxWidth: 110)
                                TextField("币种", text: $price.currency)
                                    .autocapitalization(.allCharacters)
                                    .autocorrectionDisabled()
                                    .frame(maxWidth: 70)
                                Picker("计价", selection: $price.per) {
                                    ForEach(ModelPrice.pers, id: \.self) { per in
                                        Text(ModelPrice.perLabel(per)).tag(per)
                                    }
                                }
                                .labelsHidden()
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    Button {
                        prices.append(ModelPrice(
                            model: imageModel, kind: "image"))
                    } label: {
                        Label("添加价格行", systemImage: "plus.circle")
                    }
                } header: {
                    Text("价格表（生成前报价）")
                } footer: {
                    Text("按你在这个渠道的实际计费填：图片每张、视频每秒、文本每 1k tokens。没填的类型报价时会单列「未计价」，不会瞎算。")
                }
                if store.channels.count > 1 {
                    Section {
                        Button(role: .destructive) {
                            showDelete = true
                        } label: {
                            Label("删除渠道", systemImage: "trash")
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .keyboardDoneToolbar()
            .navigationTitle("编辑渠道")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save(); dismiss() }
                }
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                name = channel.name
                baseURL = channel.baseURL
                key = store.storedKey(for: channel)
                protocolKind = channel.protocolKind
                textModel = channel.textModel
                imageModel = channel.imageModel
                videoModel = channel.videoModel
                audioModel = channel.audioModel
                enabled = channel.enabled
                prices = channel.prices
            }
            .confirmationDialog("删除这个渠道？它存的 Key 也会一起删掉。",
                                isPresented: $showDelete,
                                titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    store.deleteChannel(id: channel.id)
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private func labeledField(_ label: String, text: Binding<String>,
                              placeholder: String,
                              url: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundColor(Theme.muted)
            TextField(placeholder, text: text)
                .autocapitalization(.none).autocorrectionDisabled()
                .keyboardType(url ? .URL : .default)
                .submitLabel(.done)
        }
    }

    private func modelAssignRow(_ label: String, binding: Binding<String>,
                                placeholder: String = "") -> some View {
        HStack(spacing: 8) {
            Text(label)
            Spacer()
            TextField(placeholder, text: binding)
                .multilineTextAlignment(.trailing)
                .autocapitalization(.none).autocorrectionDisabled()
                .submitLabel(.done)
                .foregroundColor(Theme.muted)
            if !fetchedModels.isEmpty {
                Menu {
                    ForEach(fetchedModels, id: \.self) { model in
                        Button(model) { binding.wrappedValue = model }
                    }
                } label: {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption)
                }
            }
        }
    }

    private func draftChannel() -> ModelChannel {
        func trim(_ value: String) -> String {
            value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ModelChannel(
            id: channel.id,
            name: trim(name).isEmpty ? channel.name : trim(name),
            baseURL: trim(baseURL),
            apiKeyRef: channel.apiKeyRef,
            textModel: trim(textModel), imageModel: trim(imageModel),
            videoModel: trim(videoModel), audioModel: trim(audioModel),
            protocolKind: protocolKind, enabled: enabled,
            prices: prices.filter {
                $0.unitPrice.isFinite && $0.unitPrice >= 0
            })
    }

    private func save() {
        let draft = draftChannel()
        let cleanKey = key.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if store.channels.contains(where: { $0.id == draft.id }) {
            store.updateChannel(draft, apiKey: cleanKey)
        } else {
            store.addChannel(draft, apiKey: cleanKey)
        }
    }

    private func fetchModels() {
        fetching = true
        fetchResult = nil
        let draft = draftChannel()
        let draftKey = key
        Task {
            do {
                let models = try await store.fetchModels(
                    channel: draft, apiKeyOverride: draftKey)
                fetchedModels = models
                fetchResult = models.isEmpty
                    ? "连接成功，但渠道没返回模型列表"
                    : "连接成功，可用模型：\(models.joined(separator: "、"))"
            } catch {
                fetchResult = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
            fetching = false
        }
    }
}
