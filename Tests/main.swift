import Foundation
import CoreGraphics

// BeefTV canvas self-tests. Compiled and run by scripts/build-unsigned.sh
// on the macOS build runner BEFORE the IPA build; any failure fails the build.
// Covers the exact failure classes seen on device: nodes off-screen,
// node drag drift/jumping, storyboard layout overlap, persistence loss.

var failures = 0
func check(_ name: String, _ cond: Bool) {
    if cond { print("PASS \(name)") } else { failures += 1; print("FAIL \(name)") }
}
func approx(_ a: Double, _ b: Double, _ eps: Double = 0.001) -> Bool { abs(a - b) < eps }

// 1. Drag math: at any scale, node moves exactly translation/scale,
//    and repeated onChanged events do not drift (start captured once).
for scale in [0.5, 1.0, 2.0] {
    let start = CGPoint(x: 100, y: 200)
    var pos = start
    for step in 1...10 {
        pos = CanvasMath.draggedPosition(
            start: start,
            translation: CGSize(width: Double(step) * 10, height: Double(step) * -5),
            scale: scale)
    }
    check("drag scale \(scale) exact",
          approx(Double(pos.x), 100 + 100 / CanvasMath.clampScale(scale)) &&
          approx(Double(pos.y), 200 - 50 / CanvasMath.clampScale(scale)))
    // Touch-down with zero translation must not move the node (no jump).
    let still = CanvasMath.draggedPosition(start: start, translation: .zero, scale: scale)
    check("drag scale \(scale) no jump on touch", still == start)
}

// 2. Fit frames every node inside the viewport (sample project layout).
let viewport = CGSize(width: 393, height: 760)
let sample: [(x: Double, y: Double)] = [(40, 60), (300, 60), (560, 60)]
let fit = CanvasMath.fitTransform(nodes: sample, viewport: viewport)
check("fit scale clamped", fit.scale >= 0.15 && fit.scale <= 1.5)
for n in sample {
    let r = CanvasMath.nodeScreenRect(x: n.x, y: n.y, offset: fit.offset, scale: fit.scale)
    check("fit node (\(Int(n.x))) inside viewport",
          r.minX >= -1 && r.maxX <= viewport.width + 1 &&
          r.minY >= -1 && r.maxY <= viewport.height + 1)
}
check("fit anyNodeVisible", CanvasMath.anyNodeVisible(
    nodes: sample, offset: fit.offset, scale: fit.scale, viewport: viewport))

// 2b. Old 1.0.0 horizontal storyboard (8 scenes wide, far below) still frames.
let oldLayout: [(x: Double, y: Double)] = (0..<16).map { (40 + Double($0) * 280, 900) }
let fitOld = CanvasMath.fitTransform(nodes: oldLayout, viewport: viewport)
check("fit old layout visible", CanvasMath.anyNodeVisible(
    nodes: oldLayout, offset: fitOld.offset, scale: fitOld.scale, viewport: viewport))

// 2c. Camera lost far away -> visibility check detects it (triggers refit).
check("lost camera detected", !CanvasMath.anyNodeVisible(
    nodes: sample, offset: CGSize(width: -5000, height: -5000),
    scale: 0.62, viewport: viewport))

// 3. Storyboard layout rows never overlap; image left of video.
let rows = CanvasMath.storyboardPositions(sceneCount: 8)
check("storyboard 8 rows", rows.count == 8)
var overlap = false
for i in rows.indices {
    if rows[i].image.x >= rows[i].video.x { overlap = true }
    for j in rows.indices where j > i {
        if abs(rows[i].image.y - rows[j].image.y) < CanvasMath.nodeH { overlap = true }
    }
}
check("storyboard rows non-overlapping", !overlap)
// Focus camera on storyboard: first row visible and readable width.
let focusNodes = rows.flatMap { [(x: Double($0.image.x), y: Double($0.image.y)),
                                (x: Double($0.video.x), y: Double($0.video.y))] }
let focus = CanvasMath.focusTransform(nodes: focusNodes, viewport: viewport)
let firstRect = CanvasMath.nodeScreenRect(x: 40, y: 60, offset: focus.offset, scale: focus.scale)
check("focus first node visible", firstRect.intersects(CGRect(origin: .zero, size: viewport)))
check("focus scale readable", focus.scale >= 0.3)

// 4. Zoom anchor: content at viewport center stays at center.
let zoom = CanvasMath.zoomedCamera(startScale: 0.62,
                                   startOffset: CGSize(width: 20, height: 20),
                                   magnification: 2, viewport: viewport)
let centerCanvasBefore = ((viewport.width / 2 - 20) / 0.62, (viewport.height / 2 - 20) / 0.62)
let centerCanvasAfter = ((viewport.width / 2 - zoom.offset.width) / CGFloat(zoom.scale),
                         (viewport.height / 2 - zoom.offset.height) / CGFloat(zoom.scale))
check("zoom center anchored",
      approx(Double(centerCanvasBefore.0), Double(centerCanvasAfter.0), 0.01) &&
      approx(Double(centerCanvasBefore.1), Double(centerCanvasAfter.1), 0.01))

// 5. Persistence round-trip keeps nodes, positions, connections.
let n1 = CanvasNode(kind: .image, title: "镜头1 首帧", prompt: "p", x: 40, y: 60)
let n2 = CanvasNode(kind: .video, title: "镜头1 视频", prompt: "q", x: 300, y: 60, duration: 6)
let project = Project(name: "测试", nodes: [n1, n2],
                      connections: [Connection(from: n1.id, to: n2.id)])
let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
if let data = try? enc.encode([project]),
   let back = try? dec.decode([Project].self, from: data), let p = back.first {
    check("persistence nodes kept", p.nodes.count == 2 && p.connections.count == 1)
    check("persistence positions kept",
          p.nodes[0].x == 40 && p.nodes[1].x == 300 && p.nodes[0].y == 60)
    check("persistence connection endpoints",
          p.connections[0].from == p.nodes[0].id && p.connections[0].to == p.nodes[1].id)
} else {
    check("persistence round-trip", false)
}

// 6. Storyboard JSON parse (with prose around it, like real model output).
let modelText = """
好的，这是分镜：
{"title":"最后一瓶水","scenes":[
 {"title":"镜头1","image_prompt":"废墟少年握水瓶","video_prompt":"镜头推近","duration":6},
 {"title":"镜头2","image_prompt":"陌生人走来","video_prompt":"少年抬头","duration":99}]}
希望你喜欢
"""
if let parsed = StoryboardParser.parse(modelText) {
    check("parse title", parsed.title == "最后一瓶水")
    check("parse scenes", parsed.scenes.count == 2 &&
          parsed.scenes[0].imagePrompt == "废墟少年握水瓶")
    check("parse duration clamped", parsed.scenes[1].duration == 15)
} else {
    check("parse storyboard", false)
}
check("parse garbage rejected", StoryboardParser.parse("没有JSON") == nil)

// 7. Coordinate sanitization.
check("sanitize NaN", CanvasMath.sanitized(.nan, fallback: 40) == 40)
check("sanitize inf", CanvasMath.sanitized(.infinity, fallback: 60) == 60)
check("sanitize huge", CanvasMath.sanitized(1e12, fallback: 40) == 40)
check("sanitize normal kept", CanvasMath.sanitized(300, fallback: 40) == 300)

// 8. Assistant discuss-first flow: plan detection, latest plan wins,
//    conversion prompt carries plan + discussion, styles are visible.
let planText = """
【方案】最后一瓶水
概念：末日少年分水给陌生人，钩子是身后脚步声。
镜头大纲：镜头1废墟找水；镜头2陌生人出现；镜头3分水；镜头4反转。
时长/画幅：36秒，竖屏9:16。这个方向行吗？
"""
check("plan detected", AssistantFlow.looksLikePlan(planText))
check("plain chat not plan", !AssistantFlow.looksLikePlan("好的，你说得对。"))
check("short scheme mention not plan",
      !AssistantFlow.looksLikePlan("这个方案不错，镜头也好。"))
let flowMsgs = [
    ChatMessage(role: "assistant", text: "问候"),
    ChatMessage(role: "user", text: "想法"),
    ChatMessage(role: "assistant", text: planText, isPlan: true),
    ChatMessage(role: "user", text: "改一下结尾"),
    ChatMessage(role: "assistant", text: planText + "（新版）", isPlan: true),
]
check("latest plan is newest",
      AssistantFlow.latestPlanIndex(in: flowMsgs) == 4)
check("no plan yet",
      AssistantFlow.latestPlanIndex(in: Array(flowMsgs.prefix(2))) == nil)
let conv = AssistantFlow.conversionPrompt(
    plan: planText, conversation: ["用户：结尾要反转"], styles: ["竖屏9:16"])
check("conversion includes plan", conv.contains("【方案】最后一瓶水"))
check("conversion includes discussion", conv.contains("结尾要反转"))
check("conversion includes styles", conv.contains("风格要求：竖屏9:16"))
check("outgoing appends styles visibly",
      AssistantFlow.outgoingText("拍猫", styles: ["动漫风"]) == "拍猫\n风格要求：动漫风")
check("outgoing no double styles",
      AssistantFlow.outgoingText("拍猫\n风格要求：动漫风", styles: ["动漫风"])
        == "拍猫\n风格要求：动漫风")
check("plan prompt forbids building",
      AssistantFlow.planSystemPrompt.contains("绝不声称已经建好项目"))

// 9. Assistant tooling: definitions, argument parsing, workspace
//    execution, layout assignment, quote math, agent-loop gating.
let defs = AgentTools.definitions()
let defNames = defs.compactMap {
    ($0["function"] as? [String: Any])?["name"] as? String
}
check("tool definitions complete", defNames == AgentTools.allNames)
check("gated tools", AgentTools.isGated("generate_image")
      && AgentTools.isGated("generate_video")
      && AgentTools.isGated("delete_node")
      && !AgentTools.isGated("create_node")
      && !AgentTools.isGated("inspect_canvas"))
check("args empty ok", (try? AgentTools.parseArguments(""))?.isEmpty == true)
check("args valid", (try? AgentTools.parseArguments(#"{"kind":"image"}"#))?["kind"] as? String == "image")
check("args invalid rejected", (try? AgentTools.parseArguments("not json")) == nil)
check("args array rejected", (try? AgentTools.parseArguments("[1,2]")) == nil)
check("aspect default", (try? AgentTools.validAspect(nil)) == "9:16")
check("aspect fullwidth colon", (try? AgentTools.validAspect("16：9")) == "16:9")
check("aspect invalid rejected", (try? AgentTools.validAspect("2:1")) == nil)
check("duration clamped", AgentTools.clampedDuration(99) == 15
      && AgentTools.clampedDuration(1) == 4
      && AgentTools.clampedDuration(nil) == 6)

var ws = AgentWorkspace(projects: [], currentProjectID: nil)
func toolCall(_ name: String, _ args: String) -> ToolCallRequest {
    ToolCallRequest(id: "call_\(name)", name: name, argumentsJSON: args)
}
check("inspect without project fails",
      !ws.execute(toolCall("inspect_canvas", "{}")).ok)
let created = ws.execute(toolCall("create_project", #"{"name":"测试片"}"#))
check("create_project ok", created.ok && created.createdProjectID != nil
      && ws.currentProjectID == created.createdProjectID)
check("create_project missing name fails",
      !ws.execute(toolCall("create_project", "{}")).ok)
let img1 = ws.execute(toolCall("create_node",
    #"{"kind":"image","title":"镜头1 首帧","prompt":"废墟少年","aspect_ratio":"9:16"}"#))
let vid1 = ws.execute(toolCall("create_node",
    #"{"kind":"video","title":"镜头1 视频","prompt":"镜头推近","duration":99}"#))
let img2 = ws.execute(toolCall("create_node",
    #"{"kind":"image","title":"镜头2 首帧","prompt":"递水"}"#))
check("create_node ok", img1.ok && vid1.ok && img2.ok)
check("create_node bad kind fails",
      !ws.execute(toolCall("create_node",
          #"{"kind":"hologram","title":"x","prompt":"y"}"#)).ok)
check("create_node missing prompt fails",
      !ws.execute(toolCall("create_node",
          #"{"kind":"image","title":"x"}"#)).ok)
check("create_node bad aspect fails",
      !ws.execute(toolCall("create_node",
          #"{"kind":"image","title":"x","prompt":"y","aspect_ratio":"2:1"}"#)).ok)
if let proj = ws.projects.first(where: { $0.id == created.createdProjectID }) {
    let nImg1 = proj.nodes.first { $0.title == "镜头1 首帧" }
    let nVid1 = proj.nodes.first { $0.title == "镜头1 视频" }
    let nImg2 = proj.nodes.first { $0.title == "镜头2 首帧" }
    check("layout image col row0", nImg1?.x == 40 && nImg1?.y == 60)
    check("layout video col row0", nVid1?.x == 300 && nVid1?.y == 60)
    check("layout image row1", nImg2?.x == 40 && nImg2?.y == 360)
    check("layout duration clamped in node", nVid1?.duration == 15)
} else {
    check("layout project exists", false)
}
let inspect = ws.execute(toolCall("inspect_canvas", "{}"))
check("inspect ok with short ids", inspect.ok
      && inspect.contentForModel.contains("镜头1 首帧")
      && inspect.summary.contains("3 个节点"))
let conn = ws.execute(toolCall("connect_nodes",
    #"{"from":"镜头1 首帧","to":"镜头1 视频"}"#))
check("connect by title ok", conn.ok)
check("connect duplicate idempotent",
      ws.execute(toolCall("connect_nodes",
          #"{"from":"镜头1 首帧","to":"镜头1 视频"}"#)).ok
      && ws.projects[0].connections.count == 1)
check("connect self rejected",
      !ws.execute(toolCall("connect_nodes",
          #"{"from":"镜头1 首帧","to":"镜头1 首帧"}"#)).ok)
check("connect unknown rejected",
      !ws.execute(toolCall("connect_nodes",
          #"{"from":"不存在","to":"镜头1 视频"}"#)).ok)
// Update by short id and by unique substring; ambiguous substring fails.
let shortID = AgentWorkspace.shortID(ws.projects[0].nodes[0].id)
check("update by short id", ws.execute(toolCall("update_node",
    "{\"node\":\"\(shortID)\",\"prompt\":\"新画面\"}")).ok
    && ws.projects[0].nodes[0].prompt == "新画面")
check("update ambiguous rejected",
      !ws.execute(toolCall("update_node",
          #"{"node":"镜头","prompt":"x"}"#)).ok)
check("update no fields rejected",
      !ws.execute(toolCall("update_node",
          #"{"node":"镜头2 首帧"}"#)).ok)
// Generate: kind mismatch, then success marks queued + generation ids.
check("generate wrong kind rejected",
      !ws.execute(toolCall("generate_video",
          #"{"node":"镜头1 首帧"}"#)).ok)
let gen = ws.execute(toolCall("generate_image", #"{"node":"镜头1 首帧"}"#))
check("generate_image ok queued", gen.ok
      && gen.generationNodeID == ws.projects[0].nodes[0].id
      && gen.generationProjectID == ws.projects[0].id
      && ws.projects[0].nodes[0].status == .queued)
check("generate while queued rejected",
      !ws.execute(toolCall("generate_image",
          #"{"node":"镜头1 首帧"}"#)).ok)
// Plan + quote.
let plan = ws.execute(toolCall("plan_update",
    #"{"steps":["建项目","建节点","连接","汇总"],"completed":2}"#))
check("plan_update steps", plan.ok && plan.planSteps?.count == 4
      && plan.planSteps?[0].status == "done"
      && plan.planSteps?[2].status == "running"
      && plan.planSteps?[3].status == "pending")
check("plan_update empty rejected",
      !ws.execute(toolCall("plan_update", #"{"steps":[]}"#)).ok)
let quote = QuoteEstimate(images: 6, videos: 6, avgVideoSeconds: 6)
check("quote math seconds", quote.estimatedSeconds == 6 * 30 + 6 * 90)
check("quote math tokens", quote.estimatedTokens == 6 * 2000 + 6 * 6 * 4000)
check("quote labeled estimate", quote.summary.contains("估算")
      && quote.summary.contains("非实际计费"))
let quoteTool = ws.execute(toolCall("quote_estimate",
    #"{"images":2,"videos":1,"avg_video_seconds":10}"#))
check("quote tool ok", quoteTool.ok
      && quoteTool.contentForModel.contains("estimated_seconds"))
// Delete removes node + its connections.
let del = ws.execute(toolCall("delete_node", #"{"node":"镜头1 视频"}"#))
check("delete ok", del.ok && ws.projects[0].nodes.count == 2
      && ws.projects[0].connections.isEmpty)
check("unknown tool rejected",
      !ws.execute(toolCall("fly_to_moon", "{}")).ok)

// 10. Chat response parsing + history continuation shape.
let fakeResp: [String: Any] = ["choices": [[
    "finish_reason": "tool_calls",
    "message": ["content": NSNull(),
                "tool_calls": [[
                    "id": "call_abc", "type": "function",
                    "function": ["name": "create_node",
                                 "arguments": #"{"kind":"image","title":"镜头2 首帧","prompt":"递水"}"#],
                ]]],
]]]
let parsedResp = AgentTools.parseChatResponse(fakeResp)
check("parse tool_calls", parsedResp.toolCalls.count == 1
      && parsedResp.toolCalls[0].id == "call_abc"
      && parsedResp.toolCalls[0].name == "create_node"
      && parsedResp.text.isEmpty)
let plainResp = AgentTools.parseChatResponse(
    ["choices": [["message": ["content": "建好了"]]]])
check("parse plain text", plainResp.text == "建好了"
      && plainResp.toolCalls.isEmpty)
let history = AgentTools.appendingResults(
    to: [["role": "user", "content": "建节点"]],
    calls: parsedResp.toolCalls,
    results: [ToolExecutionResult(callID: "call_abc", name: "create_node",
                                  ok: true, summary: "ok",
                                  contentForModel: #"{"ok":true}"#)])
check("history assistant tool_calls turn",
      (history[1]["tool_calls"] as? [[String: Any]])?.count == 1)
check("history tool result turn", history[2]["role"] as? String == "tool"
      && history[2]["tool_call_id"] as? String == "call_abc")

// 11. Agent loop state machine with fake responses.
let genCall = ToolCallRequest(id: "c1", name: "generate_image",
                              argumentsJSON: #"{"node":"镜头1 首帧"}"#)
let readCall = ToolCallRequest(id: "c2", name: "inspect_canvas",
                               argumentsJSON: "{}")
check("loop plain text finishes",
      AgentLoop.decide(response: AgentResponse(text: "好了"),
                       state: AgentLoopState()) == .finished("好了"))
check("loop read tool executes unauthorized",
      AgentLoop.decide(response: AgentResponse(toolCalls: [readCall]),
                       state: AgentLoopState()) == .execute([readCall]))
check("loop gated tool awaits confirmation",
      AgentLoop.decide(response: AgentResponse(toolCalls: [genCall]),
                       state: AgentLoopState())
          == .awaitConfirmation([genCall]))
check("loop gated batch with read still gated",
      AgentLoop.decide(response: AgentResponse(toolCalls: [readCall, genCall]),
                       state: AgentLoopState())
          == .awaitConfirmation([readCall, genCall]))
check("loop authorized gated executes",
      AgentLoop.decide(response: AgentResponse(toolCalls: [genCall]),
                       state: AgentLoopState(authorized: true))
          == .execute([genCall]))
check("loop round limit",
      AgentLoop.decide(response: AgentResponse(toolCalls: [readCall]),
                       state: AgentLoopState(round: 8, maxRounds: 8))
          == .roundLimit)
check("loop round limit plain text still finishes",
      AgentLoop.decide(response: AgentResponse(text: "总结"),
                       state: AgentLoopState(round: 8, maxRounds: 8))
          == .finished("总结"))

// 12. Tool-request routing: operations vs ideation.
check("route generate shot", AssistantFlow.isToolRequest("生成镜头1首帧"))
check("route delete", AssistantFlow.isToolRequest("删掉镜头2视频节点"))
check("route edit prompt",
      AssistantFlow.isToolRequest("把镜头2提示词改成夜晚"))
check("route inspect", AssistantFlow.isToolRequest("看看画布里有什么"))
check("route quote", AssistantFlow.isToolRequest("全部生成要多少token，估价一下"))
check("route idea not hijacked",
      !AssistantFlow.isToolRequest("做一部末日短剧，少年找到最后一瓶水"))
check("route chat not hijacked",
      !AssistantFlow.isToolRequest("你觉得这个结尾怎么样"))
check("execute prompt sequence",
      AssistantFlow.agentExecuteSystemPrompt.contains("plan_update")
      && AssistantFlow.agentExecuteSystemPrompt.contains("create_project")
      && AssistantFlow.agentExecuteSystemPrompt.contains("connect_nodes")
      && AssistantFlow.agentExecuteSystemPrompt.contains("不要给坐标"))

// 13. Phase 2 migration: a 1.1.0 projects.json (no Phase 2 keys at all)
//     must decode losslessly with defaults filled in.
let legacyJSON = """
[{"id":"11111111-1111-1111-1111-111111111111","name":"旧项目",
"createdAt":"2026-12-22T10:00:00Z","updatedAt":"2026-12-22T10:00:00Z",
"nodes":[
 {"id":"22222222-2222-2222-2222-222222222222","kind":"image","title":"镜头1 首帧",
  "prompt":"废墟少年","x":40,"y":60,"aspectRatio":"9:16","duration":6,
  "generateAudio":true,"status":"done","progress":100,
  "resultURL":"https://example.com/a.jpg","createdAt":"2026-12-22T10:00:00Z"},
 {"id":"33333333-3333-3333-3333-333333333333","kind":"text","title":"梗概",
  "prompt":"少年分水","x":300,"y":60,"aspectRatio":"9:16","duration":6,
  "generateAudio":true,"status":"idle","progress":0,
  "createdAt":"2026-12-22T10:00:00Z"}],
"connections":[{"id":"44444444-4444-4444-4444-444444444444",
 "from":"22222222-2222-2222-2222-222222222222",
 "to":"33333333-3333-3333-3333-333333333333"}]}]
"""
if let data = legacyJSON.data(using: .utf8),
   let back = try? dec.decode([Project].self, from: data), let p = back.first {
    check("migration project kept", p.name == "旧项目" && p.nodes.count == 2
          && p.connections.count == 1)
    check("migration result kept", p.nodes[0].resultURL == "https://example.com/a.jpg"
          && p.nodes[0].status == .done)
    check("migration defaults filled", p.subjects.isEmpty
          && p.nodes[0].shots.isEmpty && p.nodes[0].scriptText.isEmpty
          && p.nodes[0].subjectID == nil && p.nodes[0].groupID == nil
          && p.nodes[0].collapsed == false && p.nodes[0].groupW == 520
          && p.nodes[0].groupH == 420 && p.nodes[0].voice == "默认"
          && p.nodes[0].speed == 1.0 && p.nodes[0].emotion == "自然"
          && p.nodes[0].audioFile == nil)
} else {
    check("migration decode", false)
}

// 14. New kinds round-trip with all Phase 2 fields.
let card = SubjectCard(name: "少年", kind: "角色", desc: "十七岁，旧夹克",
                       refFiles: ["a.jpg", "b.jpg"], version: 3, locked: true)
let sbNode = CanvasNode(kind: .storyboard, title: "分镜脚本", x: 40, y: 60,
                        shots: [Shot(no: 1, visual: "废墟", dialogue: "给你",
                                     imagePrompt: "@少年 握水瓶",
                                     videoPrompt: "推近", duration: 6,
                                     subjectRefs: "@少年")],
                        scriptText: "少年找到水。")
let audioNode = CanvasNode(kind: .audio, title: "配音", prompt: "给你，水。",
                           x: 820, y: 60, voice: "女声", speed: 1.2,
                           emotion: "开心", audioFile: "a.caf")
let groupNode = CanvasNode(kind: .group, title: "第一幕", x: 0, y: 0,
                           collapsed: true, groupW: 700, groupH: 500)
var memberNode = CanvasNode(kind: .markdown, title: "设定", prompt: "# 世界",
                            x: 100, y: 100)
memberNode.groupID = groupNode.id
let subjectNode = CanvasNode(kind: .subject, title: "少年", x: 560, y: 60,
                             subjectID: card.id)
let p2 = Project(name: "Phase2",
                 nodes: [sbNode, audioNode, groupNode, memberNode, subjectNode],
                 connections: [], subjects: [card])
if let data = try? enc.encode([p2]),
   let back = try? dec.decode([Project].self, from: data), let p = back.first {
    check("phase2 round-trip equal", p == p2)
    check("phase2 kinds labels", NodeKind.allCases.count == 8
          && NodeKind.storyboard.label == "分镜脚本"
          && NodeKind.audio.isGeneratable
          && !NodeKind.storyboard.isGeneratable
          && !NodeKind.subject.isGeneratable
          && !NodeKind.group.isGeneratable
          && !NodeKind.markdown.isGeneratable
          && !NodeKind.text.isGeneratable)
} else {
    check("phase2 round-trip", false)
}

// 15. ShotOps add/delete/move/renumber.
var shots = ShotOps.add([], shot: Shot(visual: "一"))
shots = ShotOps.add(shots, shot: Shot(visual: "二"))
shots = ShotOps.add(shots, shot: Shot(visual: "三"))
check("shotops add renumbers", shots.map { $0.no } == [1, 2, 3])
shots = ShotOps.move(shots, from: 0, to: 3)
check("shotops move to end", shots.map { $0.visual } == ["二", "三", "一"]
      && shots.map { $0.no } == [1, 2, 3])
shots = ShotOps.move(shots, from: 2, to: 0)
check("shotops move to front", shots.map { $0.visual } == ["一", "二", "三"])
shots = ShotOps.delete(shots, at: 1)
check("shotops delete renumbers", shots.map { $0.visual } == ["一", "三"]
      && shots.map { $0.no } == [1, 2])
check("shotops delete out of range safe",
      ShotOps.delete(shots, at: 99).count == 2)
check("shotops total duration",
      ShotOps.totalDuration([Shot(duration: 6), Shot(duration: 4)]) == 10)

// 16. SubjectRef parsing + injection.
check("subjectref parse basic",
      SubjectRef.names(in: "@少年 在 @废墟街道 握着水瓶") == ["少年", "废墟街道"])
check("subjectref parse punctuation stops",
      SubjectRef.names(in: "@少年，抬头看@陌生人。") == ["少年", "陌生人"])
check("subjectref parse bracketed",
      SubjectRef.names(in: "@「少年阿明」走来") == ["少年阿明"])
check("subjectref dedupe",
      SubjectRef.names(in: "@少年 和 @少年") == ["少年"])
check("subjectref none", SubjectRef.names(in: "没有引用").isEmpty)
let injectCards = [
    SubjectCard(name: "少年", kind: "角色", desc: "十七岁，旧夹克",
                refFiles: ["boy.jpg"]),
    SubjectCard(name: "废墟街道", kind: "场景", desc: "开裂柏油路",
                refFiles: ["street.jpg", "boy.jpg"]),
]
let injected = SubjectRef.inject(prompt: "@少年 站在 @废墟街道，@路人甲 路过",
                                 subjects: injectCards)
check("subjectref inject appends settings",
      injected.prompt.contains("【主体设定】")
      && injected.prompt.contains("少年（角色）：十七岁，旧夹克")
      && injected.prompt.contains("废墟街道（场景）：开裂柏油路")
      && !injected.prompt.contains("路人甲（"))
check("subjectref inject collects refs deduped",
      injected.refFiles == ["boy.jpg", "street.jpg"])
let noInject = SubjectRef.inject(prompt: "普通提示词", subjects: injectCards)
check("subjectref no-op without refs",
      noInject.prompt == "普通提示词" && noInject.refFiles.isEmpty)

// 17. Storyboard shots JSON parse (AI拆镜 shape + variants).
let shotsJSON = """
这是镜头表：
{"shots":[
 {"visual":"废墟找水","dialogue":"","image_prompt":"@少年 握水瓶","video_prompt":"推近","duration":6,"subjects":"@少年"},
 {"visual":"递水","dialogue":"给你","image_prompt":"递水特写","video_prompt":"手部特写","duration":99,"subjects":["少年","陌生人"]}]}
"""
if let parsedShots = StoryboardShotsParser.parse(shotsJSON) {
    check("shots parse count+renumber", parsedShots.count == 2
          && parsedShots[0].no == 1 && parsedShots[1].no == 2)
    check("shots parse fields", parsedShots[0].visual == "废墟找水"
          && parsedShots[1].dialogue == "给你"
          && parsedShots[0].imagePrompt == "@少年 握水瓶")
    check("shots parse duration clamped", parsedShots[1].duration == 15)
    check("shots parse subjects array",
          parsedShots[1].subjectRefs == "@少年 @陌生人")
} else {
    check("shots parse", false)
}
check("shots parse garbage rejected",
      StoryboardShotsParser.parse("没有JSON") == nil)

// 18. BatchLogic concurrency + progress.
let batchIDs = (0..<5).map { _ in UUID() }
let batchItems = batchIDs.map { BatchItem(id: $0, kind: "image") }
check("batch next runnable respects limit",
      BatchLogic.nextRunnable(items: batchItems, runningCount: 0)
          == Array(batchIDs.prefix(3)))
check("batch next runnable with running",
      BatchLogic.nextRunnable(items: batchItems, runningCount: 2)
          == Array(batchIDs.prefix(1)))
check("batch next runnable full",
      BatchLogic.nextRunnable(items: batchItems, runningCount: 3).isEmpty)
var mixedBatch = batchItems
mixedBatch[0].status = "done"; mixedBatch[1].status = "failed"
mixedBatch[2].status = "running"
let batchProgress = BatchLogic.progress(items: mixedBatch)
check("batch progress", batchProgress.done == 1 && batchProgress.total == 5
      && batchProgress.failed == 1)
let batchSummary = BatchLogic.summary(projectID: nil, items: mixedBatch)
check("batch summary", batchSummary.isActive && batchSummary.queued == 2
      && batchSummary.failedNodeIDs == [batchIDs[1]])

// 19. Script import: markdown strip + docx XML strip + stored zip.
let mdText = ScriptImport.plainText(fromMarkdown: """
# 第一场
**少年**走进废墟。
- 找到水瓶
> 旁白：风很大
[链接文字](https://example.com) 和 `代码`
""")
check("markdown strip", mdText.contains("第一场") && mdText.contains("少年走进废墟")
      && !mdText.contains("#") && !mdText.contains("**")
      && mdText.contains("链接文字") && !mdText.contains("https://"))
let docXML = "<w:document><w:body><w:p><w:r><w:t>少年找到水。</w:t></w:r></w:p>"
    + "<w:p><w:r><w:t>他说：&quot;给你&quot;&amp;笑了</w:t></w:r></w:p></w:body></w:document>"
check("docx xml strip",
      ScriptImport.textFromDocumentXML(docXML) == "少年找到水。\n他说：\"给你\"&笑了")
// Minimal stored (uncompressed) zip with word/document.xml, built by hand.
func storedZip(name: String, payload: Data) -> Data {
    var out = Data()
    func u16(_ v: Int) { out.append(UInt8(v & 0xff)); out.append(UInt8((v >> 8) & 0xff)) }
    func u32(_ v: Int) {
        out.append(UInt8(v & 0xff)); out.append(UInt8((v >> 8) & 0xff))
        out.append(UInt8((v >> 16) & 0xff)); out.append(UInt8((v >> 24) & 0xff))
    }
    let nameBytes = [UInt8](name.utf8)
    u32(0x04034b50); u16(20); u16(0); u16(0); u16(0); u16(0); u32(0)
    u32(payload.count); u32(payload.count); u16(nameBytes.count); u16(0)
    out.append(contentsOf: nameBytes); out.append(payload)
    let cdStart = out.count
    u32(0x02014b50); u16(20); u16(20); u16(0); u16(0); u16(0); u16(0); u32(0)
    u32(payload.count); u32(payload.count); u16(nameBytes.count)
    u16(0); u16(0); u16(0); u16(0); u32(0); u32(0)
    out.append(contentsOf: nameBytes)
    let cdSize = out.count - cdStart
    u32(0x06054b50); u16(0); u16(0); u16(1); u16(1); u32(cdSize); u32(cdStart); u16(0)
    return out
}
let docxData = storedZip(name: "word/document.xml",
                         payload: Data(docXML.utf8))
check("docx stored zip extraction",
      ScriptImport.docxText(from: docxData) == "少年找到水。\n他说：\"给你\"&笑了")
check("docx garbage rejected",
      ScriptImport.docxText(from: Data("not a zip".utf8)) == nil)

// 20. Group containment (center-in-frame).
check("group contains center",
      GroupLogic.containsCenter(groupX: 0, groupY: 0, groupW: 520, groupH: 420,
                                nodeX: 100, nodeY: 80))
check("group rejects outside",
      !GroupLogic.containsCenter(groupX: 0, groupY: 0, groupW: 520, groupH: 420,
                                 nodeX: 600, nodeY: 80))
check("group edge center counts",
      GroupLogic.containsCenter(groupX: 0, groupY: 0, groupW: 520, groupH: 420,
                                nodeX: 520 - 105, nodeY: 420 - 125))

// 21. Phase 2 agent tools end-to-end on the workspace.
var ws2 = AgentWorkspace(projects: [], currentProjectID: nil)
_ = ws2.execute(toolCall("create_project", #"{"name":"分镜片"}"#))
let sbTool = ws2.execute(toolCall("create_storyboard",
    #"{"title":"分镜脚本","script":"少年找到水","shots":[{"visual":"找水","image_prompt":"@少年 握水瓶","duration":6}]}"#))
check("tool create_storyboard", sbTool.ok
      && ws2.projects[0].nodes.first?.kind == .storyboard
      && ws2.projects[0].nodes.first?.shots.count == 1)
check("tool add_shot", ws2.execute(toolCall("add_shot",
    #"{"node":"分镜脚本","visual":"递水","dialogue":"给你","duration":5}"#)).ok
    && ws2.projects[0].nodes[0].shots.count == 2
    && ws2.projects[0].nodes[0].shots[1].no == 2)
check("tool update_shot", ws2.execute(toolCall("update_shot",
    #"{"node":"分镜脚本","shot_no":2,"visual":"递水特写"}"#)).ok
    && ws2.projects[0].nodes[0].shots[1].visual == "递水特写")
check("tool update_shot missing shot fails",
      !ws2.execute(toolCall("update_shot",
          #"{"node":"分镜脚本","shot_no":9,"visual":"x"}"#)).ok)
let subjTool = ws2.execute(toolCall("create_subject",
    #"{"name":"少年","kind":"角色","desc":"十七岁，旧夹克"}"#))
check("tool create_subject", subjTool.ok
      && ws2.projects[0].subjects.count == 1
      && ws2.projects[0].nodes.contains(where: {
          $0.kind == .subject && $0.subjectID == ws2.projects[0].subjects[0].id
      }))
check("tool create_subject duplicate fails",
      !ws2.execute(toolCall("create_subject", #"{"name":"少年"}"#)).ok)
check("tool create_subject bad kind fails",
      !ws2.execute(toolCall("create_subject",
          #"{"name":"猫","kind":"动物"}"#)).ok)
_ = ws2.execute(toolCall("create_node",
    #"{"kind":"image","title":"镜头1 首帧","prompt":"@少年 握水瓶"}"#))
_ = ws2.execute(toolCall("create_node",
    #"{"kind":"audio","title":"配音1","prompt":"给你，水。"}"#))
check("tool create_node audio kind ok",
      ws2.projects[0].nodes.contains(where: { $0.kind == .audio }))
let batchTool = ws2.execute(toolCall("batch_generate", #"{"kind":"all"}"#))
check("tool batch_generate queues generatable only", batchTool.ok
      && batchTool.batchNodeIDs.count == 2
      && batchTool.batchProjectID == ws2.projects[0].id)
check("tool batch_generate gated", AgentTools.isGated("batch_generate"))
check("tool batch_generate empty fails",
      !ws2.execute(toolCall("batch_generate", #"{"kind":"video"}"#)).ok)
let inspect2 = ws2.execute(toolCall("inspect_canvas", "{}"))
check("inspect includes subjects+shots", inspect2.ok
      && inspect2.contentForModel.contains("少年")
      && inspect2.contentForModel.contains("shots"))
check("route storyboard table", AssistantFlow.isToolRequest("把分镜表建好"))
check("route subject card", AssistantFlow.isToolRequest("给少年建个主体卡"))
check("route batch", AssistantFlow.isToolRequest("批量生成全部首帧"))
check("voice preset api mapping", VoicePreset.apiVoice(for: "女声") == "nova"
      && VoicePreset.apiVoice(for: "默认") == "alloy")


if failures > 0 {
    print("SELF-TESTS FAILED: \(failures)")
    exit(1)
}
print("ALL SELF-TESTS PASSED")
