import SwiftUI
import UIKit

/// Phase 7 settings sections, embedded in SettingsView （我的）:
/// 后端服务 (URL/token/test/sync-now), MCP 配置导出 for Claude
/// Code/Codex, and external MCP server CRUD + test. Tokens live in
/// the Keychain; the exported MCP JSON embeds the backend token,
/// so the UI warns not to share it.
struct BackendSettingsSections: View {
    @EnvironmentObject var store: AppStore
    @State private var testing = false
    @State private var syncing = false
    @State private var message: String? = nil
    @State private var showMCPExport = false
    @State private var editingServer: MCPServerConfig? = nil
    @State private var addingServer = false
    @State private var deleteServerTarget: MCPServerConfig? = nil

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("后端地址").font(.caption).foregroundColor(Theme.muted)
                TextField("https://beeftv.你的域名", text: $store.backendURL)
                    .autocapitalization(.none).autocorrectionDisabled()
                    .keyboardType(.URL).submitLabel(.done)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Token（只存本机钥匙串）")
                    .font(.caption).foregroundColor(Theme.muted)
                SecureField("服务器 BEEFTV_TOKEN", text: $store.backendToken)
                    .autocapitalization(.none).autocorrectionDisabled()
                    .submitLabel(.done)
            }
            Button {
                testConnection()
            } label: {
                HStack {
                    if testing { ProgressView() }
                    Label(testing ? "测试中…" : "测试连接",
                          systemImage: "server.rack")
                }
            }
            .disabled(testing || syncing || !store.backendConfigured)
            if let capabilities = store.backendCapabilities {
                Text(capabilities.summary).font(.subheadline)
                    .foregroundColor(Theme.muted)
            }
            Button {
                syncNow()
            } label: {
                HStack {
                    if syncing { ProgressView() }
                    Label(syncing ? "同步中…" : "立即同步全部项目",
                          systemImage: "arrow.triangle.2.circlepath")
                }
            }
            .disabled(syncing || testing || !store.backendConfigured)
            if let message {
                Text(message).font(.subheadline)
                    .foregroundColor(message.hasPrefix("连接成功")
                                     || message.hasPrefix("同步完成")
                                     ? .green : .orange)
            }
        } header: {
            Text("后端服务")
        } footer: {
            Text("自建后端（仓库 server/ 目录，部署说明在 server/README.md）："
                 + "Whisper 转写、去字幕/超分/拆镜、审片、项目云同步。"
                 + "没配置也能用：自动字幕走本机语音识别，审片直连当前渠道。"
                 + "单项目同步在「项目」页长按卡片。")
        }

        Section {
            Button {
                showMCPExport = true
            } label: {
                Label("导出 MCP 配置（Claude Code / Codex）",
                      systemImage: "puzzlepiece.extension")
            }
            ForEach(store.mcpServers) { server in
                HStack(spacing: 10) {
                    Image(systemName: server.enabled
                          ? "checkmark.circle.fill" : "circle")
                        .foregroundColor(server.enabled
                                         ? Theme.accent : Theme.muted)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(server.name)
                        Text(server.url).font(.caption)
                            .foregroundColor(Theme.muted).lineLimit(1)
                    }
                    Spacer()
                    Button {
                        editingServer = server
                    } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.borderless)
                }
                .contentShape(Rectangle())
                .onTapGesture { toggle(server) }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        deleteServerTarget = server
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
            }
            Button {
                addingServer = true
            } label: {
                Label("添加外部 MCP 服务器", systemImage: "plus.circle")
            }
        } header: {
            Text("MCP")
        } footer: {
            Text("导出配置让 Claude Code/Codex 连到你的后端，读写已同步的项目"
                 + "（list/get/push_project）。导出的 JSON 里带后端 Token，"
                 + "不要发给别人。外部 MCP 服务器添加后，助手可用 mcp_call"
                 + " 调用它的工具（每次调用弹确认）。点行启用/停用。")
        }
        .sheet(isPresented: $showMCPExport) {
            MCPExportView().environmentObject(store)
        }
        .sheet(item: $editingServer) { server in
            MCPServerEditorView(server: server)
                .environmentObject(store)
        }
        .sheet(isPresented: $addingServer) {
            MCPServerEditorView(server: nil)
                .environmentObject(store)
        }
        .confirmationDialog(
            "删除 MCP 服务器「\(deleteServerTarget?.name ?? "")」？它存的 Token 也会一起删掉。",
            isPresented: Binding(
                get: { deleteServerTarget != nil },
                set: { if !$0 { deleteServerTarget = nil } }),
            titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let target = deleteServerTarget { delete(target) }
                deleteServerTarget = nil
            }
            Button("取消", role: .cancel) { deleteServerTarget = nil }
        }
        .onChange(of: store.backendURL) { _ in message = nil }
        .onChange(of: store.backendToken) { _ in message = nil }
    }

    private func toggle(_ server: MCPServerConfig) {
        if let i = store.mcpServers.firstIndex(
            where: { $0.id == server.id }) {
            store.mcpServers[i].enabled.toggle()
        }
    }

    private func delete(_ server: MCPServerConfig) {
        Keychain.delete(account: server.tokenRef)
        store.mcpServers.removeAll { $0.id == server.id }
    }

    private func testConnection() {
        testing = true
        message = nil
        Task {
            do {
                message = try await store.testBackend()
            } catch {
                message = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
            testing = false
        }
    }

    private func syncNow() {
        syncing = true
        message = nil
        Task {
            do {
                message = try await store.syncAllProjects()
            } catch {
                message = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
            syncing = false
        }
    }
}

/// MCP config JSON preview + copy/share.
struct MCPExportView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    @State private var copied = false

    private var json: String {
        MCPConfigExport.json(baseURL: store.backendURL,
                             token: store.backendToken)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("把这段 JSON 加到 Claude Code / Codex 的 MCP "
                         + "配置里，它就能列出、读取、推回你已同步的"
                         + " BeefTV 项目。")
                        .font(.subheadline).foregroundColor(Theme.muted)
                    Text(json)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Theme.card).cornerRadius(12)
                    Label("JSON 里带后端 Token，等于全部权限，不要发给别人",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundColor(.orange)
                    if !store.backendConfigured {
                        Text("还没填后端地址/Token，上面是占位符，"
                             + "先在「后端服务」里填好再导出。")
                            .font(.caption).foregroundColor(Theme.muted)
                    }
                    PrimaryButton(
                        title: copied ? "已复制" : "复制配置 JSON",
                        icon: "doc.on.doc") {
                        UIPasteboard.general.string = json
                        copied = true
                    }
                }
                .padding(16)
            }
            .background(Theme.bg)
            .navigationTitle("MCP 配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// Add/edit one external MCP server + test connection (tools/list).
struct MCPServerEditorView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    var server: MCPServerConfig?

    @State private var name = ""
    @State private var url = ""
    @State private var token = ""
    @State private var enabled = true
    @State private var loaded = false
    @State private var testing = false
    @State private var testResult: String? = nil

    var body: some View {
        NavigationStack {
            Form {
                Section("服务器") {
                    TextField("名称，如 飞书 / Blender", text: $name)
                        .submitLabel(.done)
                    TextField("MCP 地址 https://…/mcp", text: $url)
                        .autocapitalization(.none).autocorrectionDisabled()
                        .keyboardType(.URL).submitLabel(.done)
                    SecureField("Token（可选，只存钥匙串）", text: $token)
                        .autocapitalization(.none).autocorrectionDisabled()
                        .submitLabel(.done)
                    Toggle("启用", isOn: $enabled)
                }
                Section {
                    Button {
                        test()
                    } label: {
                        HStack {
                            if testing { ProgressView() }
                            Label(testing ? "测试中…" : "测试连接（列工具）",
                                  systemImage: "antenna.radiowaves.left.and.right")
                        }
                    }
                    .disabled(testing || url.isEmpty)
                    if let testResult {
                        Text(testResult).font(.subheadline)
                            .foregroundColor(
                                testResult.hasPrefix("连接成功")
                                    ? .green : .red)
                    }
                } footer: {
                    Text("测试会发 initialize + tools/list。"
                         + "助手调用工具时走 mcp_call，每次弹确认。")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .keyboardDoneToolbar()
            .navigationTitle(server == nil ? "添加 MCP 服务器"
                                           : "编辑 MCP 服务器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save(); dismiss() }
                        .disabled(!isValidDraft)
                }
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                if let server {
                    name = server.name
                    url = server.url
                    token = store.mcpToken(for: server)
                    enabled = server.enabled
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var isValidDraft: Bool {
        let cleanName = name.trimmingCharacters(
            in: .whitespacesAndNewlines)
        let cleanURL = url.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty,
              let parsed = URL(string: cleanURL),
              parsed.scheme == "http" || parsed.scheme == "https",
              parsed.host?.isEmpty == false
        else { return false }
        // mcp_call resolves servers by name; duplicates are ambiguous.
        return !store.mcpServers.contains {
            $0.name == cleanName && $0.id != server?.id
        }
    }

    private func draft() -> MCPServerConfig {
        MCPServerConfig(
            id: server?.id ?? UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            url: url.trimmingCharacters(in: .whitespacesAndNewlines),
            tokenRef: server?.tokenRef ?? "",
            enabled: enabled)
    }

    private func save() {
        let config = draft()
        if let i = store.mcpServers.firstIndex(
            where: { $0.id == config.id }) {
            store.mcpServers[i] = config
        } else {
            store.mcpServers.append(config)
        }
        store.setMCPToken(
            token.trimmingCharacters(in: .whitespacesAndNewlines),
            for: config)
    }

    private func test() {
        testing = true
        testResult = nil
        let config = draft()
        let draftToken = token
        Task {
            do {
                let tools = try await MCPClient(
                    url: config.url, token: draftToken).listTools()
                testResult = tools.isEmpty
                    ? "连接成功，但服务器没返回工具"
                    : "连接成功，\(tools.count) 个工具："
                        + tools.map { $0.name }.joined(separator: "、")
            } catch {
                testResult = (error as? LocalizedError)?
                    .errorDescription ?? error.localizedDescription
            }
            testing = false
        }
    }
}

/// 审片 sheet: prompt + run + result with copy / apply-as-prompt
/// helpers. Applying suggestions stays manual by design: copy a
/// suggestion, or append the whole review to a chosen video node's
/// prompt for the next generation.
struct ReviewView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    var projectID: UUID

    @State private var prompt = ""
    @State private var running = false
    @State private var result: String? = nil
    @State private var error: String? = nil
    @State private var notice: String? = nil

    private var project: Project? { store.project(id: projectID) }
    private var videoNodes: [CanvasNode] {
        (project?.nodes ?? []).filter {
            $0.kind == .video && $0.hasResult
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("从 \(videoNodes.count) 条已生成视频里抽帧，"
                         + (store.backendConfigured
                            ? "优先走后端视觉模型，没配则直连当前渠道。"
                            : "直连当前渠道的多模态模型（配置后端后可走后端审片）。"))
                        .font(.subheadline).foregroundColor(Theme.muted)
                    TextField("审片要求（可选），如：重点看人物一致性和字幕遮挡",
                              text: $prompt, axis: .vertical)
                        .lineLimit(2...4)
                        .padding(12).background(Theme.card)
                        .cornerRadius(12).foregroundColor(.white)
                    PrimaryButton(
                        title: running ? "审片中…" : "开始审片",
                        icon: "eye", busy: running) {
                        run()
                    }
                    if let error {
                        Text(error).font(.subheadline)
                            .foregroundColor(.red)
                    }
                    if let result {
                        Text(result)
                            .font(.subheadline).foregroundColor(.white)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity,
                                   alignment: .leading)
                            .padding(12).background(Theme.card)
                            .cornerRadius(12)
                        HStack(spacing: 10) {
                            Button {
                                UIPasteboard.general.string = result
                                notice = "审片意见已复制"
                            } label: {
                                Label("复制意见", systemImage: "doc.on.doc")
                                    .fontWeight(.semibold)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(Theme.card)
                                    .foregroundColor(.white)
                                    .cornerRadius(14)
                            }
                            Menu {
                                ForEach(videoNodes) { node in
                                    Button(node.title) {
                                        appendToPrompt(node: node,
                                                       text: result)
                                    }
                                }
                            } label: {
                                Label("附到视频提示词",
                                      systemImage: "text.badge.plus")
                                    .fontWeight(.semibold)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(Theme.card)
                                    .foregroundColor(Theme.accent)
                                    .cornerRadius(14)
                            }
                        }
                        Text("附到提示词后，重新生成那条视频就会带上"
                             + "审片修改要求；也可以复制后手动挑着改。")
                            .font(.caption).foregroundColor(Theme.muted)
                    }
                    if let notice {
                        Text(notice).font(.subheadline)
                            .foregroundColor(Theme.accent)
                    }
                }
                .padding(16)
            }
            .background(Theme.bg)
            .navigationTitle("审片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .keyboardDoneToolbar()
        }
        .preferredColorScheme(.dark)
    }

    private func run() {
        running = true
        error = nil
        result = nil
        notice = nil
        Task {
            do {
                result = try await store.reviewProject(
                    projectID: projectID, prompt: prompt)
            } catch {
                self.error = (error as? LocalizedError)?
                    .errorDescription ?? error.localizedDescription
            }
            running = false
        }
    }

    private func appendToPrompt(node: CanvasNode, text: String) {
        if node.prompt.contains(text) {
            notice = "这份审片意见已经附过了"
            return
        }
        store.updateNode(projectID: projectID, nodeID: node.id) {
            $0.prompt += "\n【审片修改】" + text
        }
        notice = "已附到「\(node.title)」提示词，重新生成时生效"
    }
}
