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
    var cancelled: Bool = false
    var hitRoundLimit: Bool = false
}

extension AppStore {
    /// Run the agent loop: chat turn with tools → execute tool_calls
    /// locally against the live store → feed role=tool results back →
    /// model continues. Stops on plain text, user cancellation at the
    /// confirm gate, or ~8 rounds.
    ///
    /// - authorized: true when the user confirmed a plan (or explicitly
    ///   asked to generate) — gated tools (generate_*/delete_node) run
    ///   without another card. False for ad-hoc chat: the first gated
    ///   batch pauses for `confirmHandler` (inline confirm card).
    func runAgent(messages: [[String: Any]], authorized: Bool,
                  onEvent: @escaping @MainActor (AgentEvent) -> Void,
                  confirmHandler: @escaping @MainActor ([ToolCallRequest]) async -> Bool)
        async throws -> AgentRunOutcome {
        var history = messages
        var state = AgentLoopState(authorized: authorized)
        var outcome = AgentRunOutcome()

        while true {
            let response = try await api.chatWithTools(
                model: textModel, messages: history,
                tools: AgentTools.definitions())
            switch AgentLoop.decide(response: response, state: state) {
            case .finished(let text):
                outcome.text = text
                outcome.createdProjectID = state.createdProjectID
                outcome.executedCount = state.executedCount
                finishAgentRun(createdProjectID: state.createdProjectID)
                return outcome

            case .roundLimit:
                outcome.hitRoundLimit = true
                outcome.text = "工具轮次到上限了（\(state.maxRounds) 轮），先停在这里——已执行 \(state.executedCount) 步，画布上能看到现在的样子，接着跟我说下一步就行。"
                outcome.createdProjectID = state.createdProjectID
                outcome.executedCount = state.executedCount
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
                    outcome.text = "好，已取消，没有执行。"
                    outcome.createdProjectID = state.createdProjectID
                    outcome.executedCount = state.executedCount
                    return outcome
                }
                state.authorized = true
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
            if let steps = result.planSteps {
                onEvent(.planUpdated(steps))
            }
            if let pid = result.generationProjectID,
               let nid = result.generationNodeID {
                generate(projectID: pid, nodeID: nid)
            }
            if let pid = result.batchProjectID, !result.batchNodeIDs.isEmpty {
                batchGenerate(projectID: pid, nodeIDs: result.batchNodeIDs)
            }
            if let pid = result.exportProjectID {
                exportTimeline(projectID: pid)
            }
            if let pid = result.packageProjectID {
                prepareProjectExportShare(projectID: pid)
            }
            if let pid = result.subjectSaveProjectID,
               let nid = result.subjectSaveNodeID {
                Task { _ = await saveNodeAsSubject(
                    projectID: pid, nodeID: nid) }
            }
            if let pid = result.workflowRunProjectID,
               !result.workflowRunNodeIDs.isEmpty {
                startWorkflowRun(projectID: pid,
                                 nodeIDs: result.workflowRunNodeIDs)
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
