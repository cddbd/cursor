import Foundation

/// Events the chat UI renders while the agent loop runs.
enum AgentEvent {
    case toolStarted(ToolCard)
    case toolFinished(ToolCard)
    case planUpdated([PlanStep])
}

struct AgentRunOutcome {
    var text: String = ""
    var createdProjectID: UUID? = nil
    var executedCount: Int = 0
    var failedCount: Int = 0
    var cancelled: Bool = false
    var hitRoundLimit: Bool = false
    var loopDetected: Bool = false
}

extension AppStore {
    /// Run the agent loop: chat turn with tools → execute tool_calls
    /// locally against the live store → feed role=tool results back →
    /// model continues. Stops on plain text, user cancellation at the
    /// confirm gate, or ~8 rounds.
    ///
    /// - authorized: true when the user confirmed a plan — building
    ///   nodes runs without cards and the round budget is larger.
    ///   Gated tools (generate_*/delete/batch/rough-cut/…) ALWAYS
    ///   pause for `confirmHandler`: confirming a plan to build is
    ///   not authorization to spend generation quota or delete.
    func runAgent(messages: [[String: Any]], authorized: Bool,
                  onEvent: @escaping @MainActor (AgentEvent) -> Void,
                  confirmHandler: @escaping @MainActor ([ToolCallRequest]) async -> Bool)
        async throws -> AgentRunOutcome {
        var history = messages
        // Plan execution legitimately needs more rounds (plan +
        // project + per-shot nodes/connects) than ad-hoc chat.
        var state = AgentLoopState(
            maxRounds: authorized ? 16 : 8, authorized: false)
        var outcome = AgentRunOutcome()
        var callSignatures: [String: Int] = [:]

        while true {
            let response: AgentResponse
            do {
                response = try await api.chatWithTools(
                    model: textModel, messages: history,
                    tools: AgentTools.definitions())
            } catch {
                // Partial execution must be reported, not hidden
                // behind a bare error.
                let message = (error as? LocalizedError)?
                    .errorDescription ?? error.localizedDescription
                outcome.text = state.executedCount > 0
                    ? "中途出错了：\(message)。出错前已执行 \(state.executedCount) 步（画布上能看到），剩下的没做，接着跟我说下一步就行。"
                    : "出错了：\(message)"
                outcome.createdProjectID = state.createdProjectID
                outcome.executedCount = state.executedCount
                outcome.failedCount = state.failedCount
                finishAgentRun(createdProjectID: state.createdProjectID)
                return outcome
            }
            // Identical call repeated 3+ times: the model is stuck
            // (usually retrying a failing call verbatim). Stop
            // honestly instead of burning rounds/quota.
            for call in response.toolCalls {
                let sig = call.name + "|" + call.argumentsJSON
                callSignatures[sig, default: 0] += 1
            }
            if response.toolCalls.contains(where: {
                (callSignatures[$0.name + "|" + $0.argumentsJSON] ?? 0) >= 3
            }) {
                outcome.loopDetected = true
                outcome.text = "助手重复调用同一个工具没进展，先停在这里——已执行 \(state.executedCount) 步，画布上能看到现在的样子。换个说法再让我继续。"
                outcome.createdProjectID = state.createdProjectID
                outcome.executedCount = state.executedCount
                outcome.failedCount = state.failedCount
                finishAgentRun(createdProjectID: state.createdProjectID)
                return outcome
            }
            switch AgentLoop.decide(response: response, state: state) {
            case .finished(let text):
                outcome.text = text.isEmpty
                    ? (state.executedCount > 0
                       ? "执行完了（\(state.executedCount) 步"
                           + (state.failedCount > 0
                              ? "，\(state.failedCount) 步失败，看上面的工具卡" : "")
                           + "），画布上能看到结果。"
                       : "模型没返回内容，什么都没执行。再说一次试试。")
                    : text
                outcome.createdProjectID = state.createdProjectID
                outcome.executedCount = state.executedCount
                outcome.failedCount = state.failedCount
                finishAgentRun(createdProjectID: state.createdProjectID)
                return outcome

            case .roundLimit:
                outcome.hitRoundLimit = true
                outcome.text = "工具轮次到上限了（\(state.maxRounds) 轮），先停在这里——已执行 \(state.executedCount) 步，画布上能看到现在的样子，接着跟我说下一步就行。"
                outcome.createdProjectID = state.createdProjectID
                outcome.executedCount = state.executedCount
                outcome.failedCount = state.failedCount
                finishAgentRun(createdProjectID: state.createdProjectID)
                return outcome

            case .awaitConfirmation(let calls):
                for call in calls {
                    onEvent(.toolStarted(ToolCard(
                        id: call.id, toolName: call.name,
                        label: AgentTools.label(for: call.name),
                        summary: "等待你确认…", status: "awaiting")))
                }
                let approved = await confirmHandler(calls)
                guard approved else {
                    for call in calls {
                        onEvent(.toolFinished(ToolCard(
                            id: call.id, toolName: call.name,
                            label: AgentTools.label(for: call.name),
                            summary: "已取消，没有执行", status: "failed")))
                    }
                    outcome.cancelled = true
                    outcome.text = state.executedCount > 0
                        ? "好，这批已取消，没有执行。之前已执行的 \(state.executedCount) 步不会撤销，画布上能看到。"
                        : "好，已取消，没有执行。"
                    outcome.createdProjectID = state.createdProjectID
                    outcome.executedCount = state.executedCount
                    outcome.failedCount = state.failedCount
                    return outcome
                }
                // One confirmation authorizes THIS batch only; the
                // next gated batch asks again (desktop proposal
                // scope).
                state.round += 1
                let results = await executeToolCalls(calls, state: &state,
                                               onEvent: onEvent)
                history = AgentTools.appendingResults(
                    to: history, calls: calls, results: results)

            case .execute(let calls):
                state.round += 1
                let results = await executeToolCalls(calls, state: &state,
                                               onEvent: onEvent)
                history = AgentTools.appendingResults(
                    to: history, calls: calls, results: results)
            }
        }
    }

    /// Execute one batch sequentially against the live store, emitting
    /// a card per call. Generation tools trigger the real async
    /// generation pipeline after the workspace write-back.
    private func executeToolCalls(
        _ calls: [ToolCallRequest], state: inout AgentLoopState,
        onEvent: @escaping @MainActor (AgentEvent) -> Void)
        async -> [ToolExecutionResult] {
        var results: [ToolExecutionResult] = []
        for call in calls {
            onEvent(.toolStarted(ToolCard(
                id: call.id, toolName: call.name,
                label: AgentTools.label(for: call.name),
                summary: "执行中…", status: "running")))
            var workspace = AgentWorkspace(projects: projects,
                                           currentProjectID: currentProjectID,
                                           defaultAspect: composerAspect,
                                           referenceFiles: agentReferenceFiles,
                                           channel: activeChannel,
                                           skills: allSkills,
                                           workflows: allWorkflows,
                                           activeSkillID: activeSkillID,
                                           mcpServerNames: mcpServers
                                               .filter { $0.enabled }
                                               .map { $0.name })
            var result = workspace.execute(call)
            // mcp_call is the one async tool: workspace validated
            // the server, the real JSON-RPC call happens here and
            // its text replaces the placeholder result.
            if result.ok, let server = result.mcpServerName,
               let tool = result.mcpToolName {
                do {
                    let text = try await callExternalMCP(
                        serverName: server, tool: tool,
                        argumentsJSON: result.mcpArgumentsJSON ?? "{}")
                    result.summary = "MCP「\(server)」\(tool) 已返回"
                    result.contentForModel = AgentTools.jsonString(
                        ["ok": true, "result": String(text.prefix(4000))])
                } catch {
                    let message = (error as? LocalizedError)?
                        .errorDescription ?? error.localizedDescription
                    result.ok = false
                    result.summary = message
                    result.contentForModel = AgentTools.jsonString(
                        ["ok": false, "error": message])
                }
            }
            projects = workspace.projects
            currentProjectID = workspace.currentProjectID
            if let skillID = result.appliedSkillID {
                setActiveSkill(id: skillID)
            } else if result.skillCleared {
                setActiveSkill(id: nil)
            }
            save()
            if let created = result.createdProjectID {
                state.createdProjectID = created
            }
            if result.ok { state.executedCount += 1 }
            else { state.failedCount += 1 }
            if let steps = result.planSteps {
                onEvent(.planUpdated(steps))
            }
            // Async side effects that can silently no-op: verify
            // each trigger actually started, else flip the result
            // so neither the card nor the model claims success.
            func flipFailed(_ message: String) {
                if result.ok { state.executedCount -= 1 }
                result.ok = false
                state.failedCount += 1
                result.summary = message
                result.contentForModel = AgentTools.jsonString(
                    ["ok": false, "error": message])
            }
            if let pid = result.generationProjectID,
               let nid = result.generationNodeID {
                if generatingNodeIDs.contains(nid) {
                    flipFailed("这个节点已经在生成中了，没有重复触发")
                    // Workspace marked it queued; restore running
                    // truth is the generation pipeline's job, but
                    // don't leave it stuck at queued.
                    updateNode(projectID: pid, nodeID: nid) {
                        if $0.status == .queued { $0.status = .running }
                    }
                } else {
                    generate(projectID: pid, nodeID: nid)
                }
            }
            if let pid = result.batchProjectID, !result.batchNodeIDs.isEmpty {
                if result.batchNodeIDs.allSatisfy({
                    generatingNodeIDs.contains($0) }) {
                    flipFailed("这些节点都已经在生成中了，没有重复触发批量生成")
                    for nid in result.batchNodeIDs {
                        updateNode(projectID: pid, nodeID: nid) {
                            if $0.status == .queued {
                                $0.status = .running
                            }
                        }
                    }
                } else {
                    batchGenerate(projectID: pid,
                                  nodeIDs: result.batchNodeIDs)
                }
            }
            if let pid = result.exportProjectID {
                if exportState.isRunning {
                    flipFailed("已经有一个成片在导出了，等它导完再导这个")
                } else {
                    exportTimeline(projectID: pid)
                }
            }
            if let pid = result.packageProjectID {
                if let filename = prepareProjectExportShare(
                    projectID: pid) {
                    result.summary = "工程包已打包（\(filename)），分享面板已弹出，选保存位置即可"
                    result.contentForModel = AgentTools.jsonString(
                        ["ok": true, "file": filename,
                         "note": "分享面板已弹出，等用户选择保存/发送，不要声称已经保存好"])
                } else {
                    flipFailed("工程包打包失败了，没有弹出分享面板")
                }
            }
            if let pid = result.subjectSaveProjectID,
               let nid = result.subjectSaveNodeID {
                // Await it: the card/model must know whether the
                // card was actually created.
                if let card = await saveNodeAsSubject(
                    projectID: pid, nodeID: nid) {
                    result.summary = "已把「\(card.name)」存为主体卡，提示词里 @\(card.name) 引用"
                    result.contentForModel = AgentTools.jsonString(
                        ["ok": true, "subject": card.name,
                         "note": "主体卡已建好"])
                } else {
                    flipFailed("存主体卡失败了：节点图片读不到，先确认图片已生成")
                }
            }
            if let pid = result.workflowRunProjectID,
               !result.workflowRunNodeIDs.isEmpty {
                if !startWorkflowRun(projectID: pid,
                                     nodeIDs: result.workflowRunNodeIDs) {
                    flipFailed("已经有一个工作流在运行了，等它跑完再运行这个")
                }
            }
            if call.name == "apply_workflow", result.ok,
               let pid = workspace.currentProjectID,
               let project = project(id: pid) {
                // Point the canvas at the freshly applied group.
                requestCanvasFocus(ids: project.nodes.map { $0.id })
            }
            onEvent(.toolFinished(ToolCard(
                id: call.id, toolName: call.name,
                label: AgentTools.label(for: call.name),
                summary: result.summary,
                status: result.ok ? "done" : "failed")))
            results.append(result)
        }
        return results
    }

    /// After a run that built a project, point the canvas camera at the
    /// new nodes (same focus mechanism as the storyboard builder).
    private func finishAgentRun(createdProjectID: UUID?) {
        guard let pid = createdProjectID,
              let project = project(id: pid), !project.nodes.isEmpty
        else { return }
        requestCanvasFocus(ids: project.nodes.map { $0.id })
    }
}
