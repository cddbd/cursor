import Foundation

/// Phase 6 AppStore glue for skills / workflow templates / cases.
/// Pure catalogs and run planning live in Skills.swift; this file
/// owns persistence, template instantiation into live projects,
/// and the group-as-workflow runner （分组即工作流运行）.

extension AppStore {
    // MARK: Catalogs (builtin + custom, enable state applied)

    var allSkills: [SkillDef] {
        SkillStore.merged(builtin: SkillCatalog.builtin,
                          custom: customSkills,
                          enabledIDs: enabledSkillIDs)
    }

    var allWorkflows: [WorkflowTemplate] {
        let customIDs = Set(customWorkflows.map { $0.id })
        return WorkflowCatalog.builtin.filter { !customIDs.contains($0.id) }
            + customWorkflows
    }

    var activeSkill: SkillDef? {
        guard let activeSkillID else { return nil }
        // A disabled skill is never "current": banner, toggle and
        // prompt injection must agree.
        return allSkills.first(where: {
            $0.id == activeSkillID && $0.enabled })
    }

    /// Appended to assistant system prompts while a skill is active.
    var activeSkillPrompt: String? {
        guard let skill = activeSkill else { return nil }
        return "【当前技能：\(skill.name)】\n\(skill.systemPrompt)"
    }

    private func persistSkills() {
        let d = UserDefaults.standard
        if let data = try? JSONEncoder().encode(customSkills) {
            d.set(data, forKey: "customSkillsJSON")
        }
        if let data = try? JSONEncoder().encode(customWorkflows) {
            d.set(data, forKey: "customWorkflowsJSON")
        }
        d.set(Array(enabledSkillIDs).sorted(), forKey: "enabledSkillIDs")
        if let activeSkillID {
            d.set(activeSkillID, forKey: "activeSkillID")
        } else {
            d.removeObject(forKey: "activeSkillID")
        }
    }

    // MARK: Skill state

    func setSkillEnabled(id: String, enabled: Bool) {
        enabledSkillIDs = SkillStore.toggling(
            id: id, in: enabledSkillIDs, enabled: enabled)
        if !enabled && activeSkillID == id { activeSkillID = nil }
        persistSkills()
    }

    /// Set (or clear) the assistant's active skill. Activating a
    /// skill also enables it.
    func setActiveSkill(id: String?) {
        activeSkillID = id
        if let id {
            enabledSkillIDs.insert(id)
        }
        persistSkills()
    }

    /// Add or replace a custom skill (same id replaces — importing
    /// an updated SKILL.md updates in place) and enable it.
    @discardableResult
    func addCustomSkill(_ skill: SkillDef) -> SkillDef {
        var stored = skill
        stored.builtin = false
        stored.enabled = true
        if let i = customSkills.firstIndex(where: { $0.id == stored.id }) {
            customSkills[i] = stored
        } else {
            customSkills.append(stored)
        }
        enabledSkillIDs.insert(stored.id)
        persistSkills()
        return stored
    }

    func deleteCustomSkill(id: String) {
        customSkills.removeAll(where: { $0.id == id })
        if activeSkillID == id { activeSkillID = nil }
        // Drop the enabled flag too, unless a builtin with the same
        // id resurfaces (then its enable state is the user's call).
        if !SkillCatalog.builtin.contains(where: { $0.id == id }) {
            enabledSkillIDs.remove(id)
        }
        persistSkills()
    }

    /// Import SKILL.md text (file or paste). Nil when unparseable.
    @discardableResult
    func importSkillMD(text: String) -> SkillDef? {
        guard let skill = SkillStore.parseSkillMD(text) else { return nil }
        return addCustomSkill(skill)
    }

    /// Write a skill as a shareable SKILL.md file.
    func exportSkillToFile(_ skill: SkillDef) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("beeftv-export", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        let slug = SkillStore.slug(skill.name)
        let filename = slug.isEmpty ? "SKILL.md" : "\(slug)-SKILL.md"
        let url = dir.appendingPathComponent(filename)
        try SkillStore.exportSkillMD(skill)
            .write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    // MARK: Workflow templates

    /// Save canvas nodes (a selection, or a group's members) as a
    /// reusable custom workflow template.
    @discardableResult
    func saveWorkflowTemplate(name: String, desc: String = "",
                              projectID: UUID,
                              nodeIDs: Set<UUID>) -> WorkflowTemplate? {
        guard let project = project(id: projectID) else { return nil }
        let expanded = expandedMemberIDs(project: project, nodeIDs: nodeIDs)
        let members = project.nodes.filter { expanded.contains($0.id) }
        guard members.contains(where: { $0.kind != .group }) else { return nil }
        var template = SkillStore.template(
            from: members, connections: project.connections,
            name: name, desc: desc)
        // A custom template may shadow a builtin id only by explicit
        // replacement in allWorkflows; saving from canvas always
        // gets its own id so builtins stay intact.
        if WorkflowCatalog.builtin.contains(where: { $0.id == template.id }) {
            template.id += "-mine"
        }
        if let i = customWorkflows.firstIndex(where: { $0.id == template.id }) {
            customWorkflows[i] = template
        } else {
            customWorkflows.append(template)
        }
        persistSkills()
        return template
    }

    func deleteCustomWorkflow(id: String) {
        customWorkflows.removeAll(where: { $0.id == id })
        persistSkills()
    }

    /// Instantiate a workflow into a project inside a fresh group
    /// frame, below existing work unless an offset is given.
    /// Returns the created member node IDs.
    @discardableResult
    func applyWorkflow(projectID: UUID, template: WorkflowTemplate,
                       offsetX: Double? = nil,
                       offsetY: Double? = nil) -> [UUID] {
        guard let project = project(id: projectID),
              template.effectiveNodeCount > 0 else { return [] }
        let ox = offsetX ?? (project.nodes.map { $0.x }.min() ?? 40)
        let oy = offsetY ?? (project.nodes.isEmpty
            ? 60 : (project.nodes.map { $0.y }.max() ?? 0) + 340)
        var (group, members, conns) = template.instantiate(
            offsetX: ox, offsetY: oy)
        group.title = SkillStore.uniqueTitle(
            group.title, existing: project.nodes.map { $0.title })
        var nodes = members
        // Builtin templates default to 9:16; the composer ratio the
        // user picked wins. Custom templates keep their own ratios.
        if template.builtin {
            for ni in nodes.indices
            where nodes[ni].kind == .image
                || nodes[ni].kind == .video {
                nodes[ni].aspectRatio = composerAspect
            }
        }
        let newCards = SkillStore.linkSubjects(
            nodes: &nodes, existing: project.subjects)
        mutateProject(id: projectID) { proj in
            proj.subjects.append(contentsOf: newCards)
            proj.nodes.append(group)
            proj.nodes.append(contentsOf: nodes)
            proj.connections.append(contentsOf: conns)
        }
        currentProjectID = projectID
        requestCanvasFocus(ids: nodes.map { $0.id })
        return nodes.map { $0.id }
    }

    /// 导入同款画布： new project + workflow instantiated at origin.
    @discardableResult
    func applyWorkflowToNewProject(template: WorkflowTemplate,
                                   name: String? = nil) -> Project {
        let project = addProject(name: name ?? template.name)
        applyWorkflow(projectID: project.id, template: template,
                      offsetX: 40, offsetY: 60)
        return self.project(id: project.id) ?? project
    }

    /// Expand group ids in a selection to their member ids.
    func expandedMemberIDs(project: Project, nodeIDs: Set<UUID>) -> Set<UUID> {
        var out = nodeIDs
        for node in project.nodes where node.kind == .group
            && nodeIDs.contains(node.id) {
            for member in project.nodes where member.groupID == node.id {
                out.insert(member.id)
            }
        }
        return out
    }

    // MARK: Group-as-workflow runner

    /// Fire-and-forget entry for canvas menus / agent tool.
    /// Returns false when a run is already in progress, so callers
    /// don't claim a second run started.
    @discardableResult
    func startWorkflowRun(projectID: UUID, nodeIDs: [UUID]) -> Bool {
        guard workflowRun?.running != true else { return false }
        workflowRunCancelled = false
        workflowRunTask = Task { [weak self] in
            await self?.runWorkflow(projectID: projectID, nodeIDs: nodeIDs)
        }
        return true
    }

    func runGroup(projectID: UUID, groupID: UUID) {
        guard let project = project(id: projectID) else { return }
        let members = project.nodes
            .filter { $0.groupID == groupID }.map { $0.id }
        startWorkflowRun(projectID: projectID, nodeIDs: members)
    }

    func cancelWorkflowRun() {
        workflowRunCancelled = true
        cancelBatch()
    }

    /// Run a set of nodes as a workflow: topological waves by
    /// connection (no connections → parallel), each wave through
    /// the batch queue (concurrency-limited), waiting for the wave
    /// to settle before starting downstream. A failed upstream
    /// skips its downstream (marked failed with the reason).
    /// Previously failed members are reset and retried; done
    /// members are left alone and satisfy their downstream.
    func runWorkflow(projectID: UUID, nodeIDs: [UUID]) async {
        guard let project = project(id: projectID) else { return }
        let memberIDs = expandedMemberIDs(
            project: project, nodeIDs: Set(nodeIDs))
        // Retry semantics: failed members go back to idle.
        mutateProject(id: projectID) { proj in
            for ni in proj.nodes.indices
            where memberIDs.contains(proj.nodes[ni].id)
                && proj.nodes[ni].kind.isGeneratable
                && proj.nodes[ni].status == .failed {
                proj.nodes[ni].status = .idle
                proj.nodes[ni].progress = 0
                proj.nodes[ni].errorMessage = nil
            }
        }
        guard let fresh = self.project(id: projectID) else { return }
        let candidates = fresh.nodes.filter {
            memberIDs.contains($0.id)
                && $0.kind.isGeneratable && $0.status != .done
        }
        let runIDs = candidates.filter {
            !$0.prompt.trimmingCharacters(
                in: .whitespacesAndNewlines).isEmpty
        }.map { $0.id }
        let emptyPromptCount = candidates.count - runIDs.count
        guard !runIDs.isEmpty else {
            workflowRun = WorkflowRunProgress(
                projectID: projectID, total: 0, running: false,
                message: emptyPromptCount > 0
                    ? "没有可运行的节点：\(emptyPromptCount) 个节点提示词是空的，先补提示词"
                    : "没有需要生成的节点（都已完成，或分组里没有可生成节点）")
            return
        }
        let runSet = Set(runIDs)
        var progress = WorkflowRunProgress(
            projectID: projectID, total: runIDs.count, running: true,
            message: "工作流运行中…")
        workflowRun = progress

        func refreshCounts() {
            guard let p = self.project(id: projectID) else { return }
            let mine = p.nodes.filter { runSet.contains($0.id) }
            progress.done = mine.filter { $0.status == .done }.count
            progress.failed = mine.filter { $0.status == .failed }.count
            workflowRun = progress
        }
        func memberSnapshot() -> (nodes: [CanvasNode], conns: [Connection],
                                  statuses: [UUID: GenStatus])? {
            guard let p = self.project(id: projectID) else { return nil }
            let nodes = p.nodes.filter { memberIDs.contains($0.id) }
            let conns = p.connections.filter {
                memberIDs.contains($0.from) && memberIDs.contains($0.to)
            }
            var statuses: [UUID: GenStatus] = [:]
            for node in nodes { statuses[node.id] = node.status }
            return (nodes, conns, statuses)
        }

        let deadline = Date().addingTimeInterval(30 * 60)
        var waveIndex = 0
        var timedOut = false
        while !workflowRunCancelled {
            guard let snap = memberSnapshot() else { break }
            let waves = SkillStore.waves(
                nodes: snap.nodes, connections: snap.conns,
                statuses: snap.statuses)
            guard let wave = waves.first, !wave.isEmpty else {
                if SkillStore.waitingOnRunning(
                    nodes: snap.nodes, connections: snap.conns,
                    statuses: snap.statuses) {
                    if Date() > deadline { timedOut = true; break }
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    refreshCounts()
                    continue
                }
                break
            }
            waveIndex += 1
            progress.wave = waveIndex
            progress.message = "第 \(waveIndex) 批生成中（\(wave.count) 个节点）…"
            workflowRun = progress
            batchGenerate(projectID: projectID, nodeIDs: wave)
            // Wait for the wave to settle. A wave node back at idle
            // means the batch was cancelled under us.
            var waveCancelled = false
            while !workflowRunCancelled {
                guard let p = self.project(id: projectID) else { break }
                let mine = p.nodes.filter { wave.contains($0.id) }
                if mine.contains(where: { $0.status == .idle }) {
                    waveCancelled = true
                    break
                }
                let active = mine.contains {
                    $0.status == .queued || $0.status == .running
                } || wave.contains { generatingNodeIDs.contains($0) }
                if !active { break }
                if Date() > deadline { timedOut = true; break }
                try? await Task.sleep(nanoseconds: 500_000_000)
                refreshCounts()
            }
            refreshCounts()
            if waveCancelled { workflowRunCancelled = true }
            if timedOut { break }
        }

        // Mark downstream of failures as skipped (unless cancelled,
        // where untouched nodes simply stay idle for a later run).
        var skippedCount = 0
        if !workflowRunCancelled, let snap = memberSnapshot() {
            let skipped = SkillStore.skippedDownstream(
                nodes: snap.nodes, connections: snap.conns,
                statuses: snap.statuses)
                .intersection(runSet)
            skippedCount = skipped.count
            if !skipped.isEmpty {
                mutateProject(id: projectID) { proj in
                    for ni in proj.nodes.indices
                    where skipped.contains(proj.nodes[ni].id) {
                        proj.nodes[ni].status = .failed
                        proj.nodes[ni].errorMessage =
                            "上游生成失败，已跳过（工作流运行）"
                    }
                }
                for id in skipped {
                    syncShotStatus(projectID: projectID, nodeID: id,
                                   status: "failed")
                }
            }
        }
        refreshCounts()
        progress.skipped = skippedCount
        progress.running = false
        if workflowRunCancelled {
            progress.message = "工作流已取消（完成 \(progress.done)/\(progress.total)）"
        } else if timedOut {
            progress.message = "工作流超时停下（完成 \(progress.done)/\(progress.total)，可再运行续跑）"
        } else {
            var parts = ["完成 \(progress.done)/\(progress.total)"]
            if progress.failed - skippedCount > 0 {
                parts.append("失败 \(progress.failed - skippedCount)")
            }
            if skippedCount > 0 { parts.append("跳过 \(skippedCount)") }
            if emptyPromptCount > 0 {
                parts.append("提示词为空跳过 \(emptyPromptCount)")
            }
            progress.message = "工作流跑完：" + parts.joined(separator: "，")
        }
        workflowRun = progress
    }
}
