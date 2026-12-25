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
    // iso8601 date strategy truncates sub-second precision, so compare
    // re-encoded JSON (sorted keys) instead of exact Date equality.
    let cmpEnc = JSONEncoder(); cmpEnc.dateEncodingStrategy = .iso8601
    cmpEnc.outputFormatting = [.sortedKeys]
    check("phase2 round-trip equal",
          (try? cmpEnc.encode(p)) == (try? cmpEnc.encode(p2)))
    check("phase2 kinds labels", NodeKind.allCases.count == 9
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
      && injected.prompt.contains("少年（角色·v1）：十七岁，旧夹克")
      && injected.prompt.contains("废墟街道（场景·v1）：开裂柏油路")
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


// 22. Phase 3 timeline: default tracks, ops, snap, split/trim,
//     ripple, speed, overlap, SRT/VTT/FCPXML, rough cut, migration.
var tl = TimelineDoc.default
check("timeline default tracks", tl.tracks.count == 4
      && tl.tracks.map { $0.name } == ["主视频", "配音", "背景音乐", "字幕"]
      && tl.tracks.map { $0.kind } == [.video, .audio, .audio, .subtitle]
      && tl.duration == 0 && tl.isEmpty)
check("timeline render sizes", TimelineDoc(aspectRatio: "9:16").renderSize.width == 720
      && TimelineDoc(aspectRatio: "16:9").renderSize.height == 720
      && TimelineDoc(aspectRatio: "1:1").renderSize.width == 1080)
let vTrack = tl.tracks[0].id
let subTrack = tl.tracks[3].id
let clipA = TimelineClip(trackID: vTrack, title: "镜头1 视频", start: 0,
                         duration: 6, sourceURL: "https://example.com/a.mp4")
let clipB = TimelineClip(trackID: vTrack, title: "镜头2 视频", start: 6,
                         duration: 4, sourceURL: "https://example.com/b.mp4")
tl = TimelineOps.addClip(tl, clip: clipB)
tl = TimelineOps.addClip(tl, clip: clipA)
check("timeline add sorts + duration", tl.tracks[0].clips.map { $0.title }
      == ["镜头1 视频", "镜头2 视频"] && tl.duration == 10
      && TimelineOps.totalDuration(tl) == 10)
check("timeline clipsAt", TimelineOps.clipsAt(tl, time: 6.5).map { $0.title }
      == ["镜头2 视频"] && TimelineOps.clipsAt(tl, time: 10).isEmpty)
// Move with snap: proposed 6.15 snaps onto clipA end (6); end-snap too.
let movedSnap = TimelineOps.moveClip(tl, clipID: clipB.id, toStart: 6.15)
check("timeline move snaps to edge",
      movedSnap.clip(id: clipB.id)?.start == 6)
let movedFree = TimelineOps.moveClip(tl, clipID: clipB.id, toStart: 20,
                                     snap: false)
check("timeline move free", movedFree.clip(id: clipB.id)?.start == 20
      && movedFree.duration == 24)
let movedPlayhead = TimelineOps.moveClip(tl, clipID: clipB.id, toStart: 3.1,
                                         playhead: 3)
check("timeline move snaps to playhead",
      movedPlayhead.clip(id: clipB.id)?.start == 3)
check("timeline move clamps negative",
      TimelineOps.moveClip(tl, clipID: clipB.id, toStart: -5, snap: false)
          .clip(id: clipB.id)?.start == 0)
// Split: trimStart advances by left source span.
var splitDoc = TimelineOps.updateClip(tl, clipID: clipA.id) {
    $0.trimStart = 1; $0.speed = 2; $0.fadeIn = 0.5; $0.fadeOut = 0.5
}
let splitResult = TimelineOps.splitClip(splitDoc, clipID: clipA.id, at: 2)
splitDoc = splitResult.doc
let rightClip = splitResult.rightID.flatMap { splitDoc.clip(id: $0) }
check("timeline split halves", rightClip?.start == 2
      && rightClip?.duration == 4
      && splitDoc.clip(id: clipA.id)?.duration == 2)
check("timeline split trimStart advances by speed",
      rightClip?.trimStart == 1 + 2 * 2)
check("timeline split fades stay outer",
      splitDoc.clip(id: clipA.id)?.fadeOut == 0 && rightClip?.fadeIn == 0)
check("timeline split outside no-op",
      TimelineOps.splitClip(tl, clipID: clipA.id, at: 99).rightID == nil
      && TimelineOps.splitClip(tl, clipID: clipA.id, at: 0).rightID == nil)
// Trim leading/trailing.
let trimmedLead = TimelineOps.trimClip(tl, clipID: clipB.id,
                                       edge: .leading, delta: 1)
check("timeline trim leading", trimmedLead.clip(id: clipB.id)?.start == 7
      && trimmedLead.clip(id: clipB.id)?.duration == 3
      && trimmedLead.clip(id: clipB.id)?.trimStart == 1)
let trimmedTrail = TimelineOps.trimClip(tl, clipID: clipB.id,
                                        edge: .trailing, delta: -1.5)
check("timeline trim trailing",
      trimmedTrail.clip(id: clipB.id)?.duration == 2.5)
check("timeline trim leading bounded by trimStart",
      TimelineOps.trimClip(tl, clipID: clipB.id, edge: .leading, delta: -3)
          .clip(id: clipB.id)?.start == 6)
check("timeline trim min duration",
      (TimelineOps.trimClip(tl, clipID: clipB.id, edge: .trailing, delta: -99)
          .clip(id: clipB.id)?.duration ?? 0) >= TimelineOps.minClipDuration)
// Ripple delete pulls later clips left; plain delete leaves the gap.
let rippled = TimelineOps.rippleDelete(tl, clipID: clipA.id)
check("timeline ripple delete", rippled.clipCount == 1
      && rippled.clip(id: clipB.id)?.start == 0 && rippled.duration == 4)
check("timeline plain delete keeps gap",
      TimelineOps.removeClip(tl, clipID: clipA.id)
          .clip(id: clipB.id)?.start == 6)
// Speed scales duration, source span constant, clamped 0.25...4.
let sped = TimelineOps.setSpeed(tl, clipID: clipA.id, speed: 2)
check("timeline speed 2x halves duration",
      sped.clip(id: clipA.id)?.duration == 3
      && sped.clip(id: clipA.id)?.sourceSpan == 6)
check("timeline speed clamped",
      TimelineOps.setSpeed(tl, clipID: clipA.id, speed: 99)
          .clip(id: clipA.id)?.speed == 4
      && TimelineOps.setSpeed(tl, clipID: clipA.id, speed: 0.01)
          .clip(id: clipA.id)?.speed == 0.25)
// Duplicate lands right after the original.
let dup = TimelineOps.duplicateClip(tl, clipID: clipA.id)
check("timeline duplicate after original", dup.newID != nil
      && dup.doc.clip(id: dup.newID!)?.start == 6
      && dup.doc.clipCount == 3)
// Overlap detection (touching edges are fine).
check("timeline no overlap when touching",
      !TimelineOps.hasOverlap(tl.tracks[0]))
let overlapped = TimelineOps.moveClip(tl, clipID: clipB.id, toStart: 5,
                                      snap: false)
check("timeline overlap detected",
      TimelineOps.hasOverlap(overlapped.tracks[0])
      && TimelineOps.overlappingPairs(overlapped.tracks[0]).count == 1
      && !TimelineOps.validate(overlapped).isEmpty)
check("timeline validate clean doc", TimelineOps.validate(tl).isEmpty)
var dirtyDoc = tl
dirtyDoc.tracks[0].clips[0].start = -2
dirtyDoc.tracks[0].clips[0].speed = 99
let cleaned = TimelineOps.sanitized(dirtyDoc)
check("timeline sanitized clamps",
      cleaned.tracks[0].clips.allSatisfy { $0.start >= 0 && $0.speed <= 4 }
      && TimelineOps.validate(cleaned).isEmpty)
// Subtitles SRT/VTT round-trip.
var subDoc = tl
subDoc = TimelineOps.addClip(subDoc, clip: TimelineClip(
    trackID: subTrack, title: "字幕1", start: 0.5, duration: 2.5,
    text: "给你，水。"))
subDoc = TimelineOps.addClip(subDoc, clip: TimelineClip(
    trackID: subTrack, title: "字幕2", start: 6, duration: 3,
    text: "谢谢你。"))
let srt = TimelineOps.srtString(subDoc)
check("srt format", srt.contains("1\n00:00:00,500 --> 00:00:03,000\n给你，水。")
      && srt.contains("2\n00:00:06,000 --> 00:00:09,000\n谢谢你。"))
let vtt = TimelineOps.vttString(subDoc)
check("vtt format", vtt.hasPrefix("WEBVTT")
      && vtt.contains("00:00:00.500 --> 00:00:03.000"))
let parsedSubs = TimelineOps.parseSRT(srt, trackID: subTrack)
check("srt round-trip", parsedSubs.count == 2
      && parsedSubs[0].start == 0.5 && parsedSubs[0].duration == 2.5
      && parsedSubs[1].text == "谢谢你。")
check("srt parse garbage empty",
      TimelineOps.parseSRT("不是字幕", trackID: subTrack).isEmpty)
check("srt timestamp hours",
      TimelineOps.srtTimestamp(3661.25) == "01:01:01,250")
// FCPXML carries clip names, assets, rational times.
let fcpxml = TimelineOps.fcpxmlString(subDoc, projectName: "最后一瓶水")
check("fcpxml structure", fcpxml.contains("<fcpxml version=\"1.10\">")
      && fcpxml.contains("镜头1 视频") && fcpxml.contains("镜头2 视频")
      && fcpxml.contains("https://example.com/a.mp4")
      && fcpxml.contains("给你，水。")
      && fcpxml.contains("duration=\"300/30s\""))
check("fcpxml escapes xml",
      TimelineOps.fcpxmlString(subDoc, projectName: "a<b>&\"c\"")
          .contains("a&lt;b&gt;&amp;&quot;c&quot;"))
// Rough cut from storyboard: shots + dialogue subtitles + audio match.
let shotVid = CanvasNode(kind: .video, title: "镜头1 视频", prompt: "推近",
                         x: 300, y: 60, duration: 6,
                         resultURL: "https://example.com/v1.mp4")
let shotAudio = CanvasNode(kind: .audio, title: "镜头1 配音",
                           prompt: "给你，水。", x: 820, y: 60,
                           audioFile: "a1.caf")
let sbForCut = CanvasNode(kind: .storyboard, title: "分镜脚本", x: 40, y: 60,
                          shots: [
                            Shot(no: 1, visual: "找水", dialogue: "给你，水。",
                                 duration: 6, videoNodeID: shotVid.id),
                            Shot(no: 2, visual: "递水", dialogue: "谢谢",
                                 duration: 4),
                          ])
let cutProject = Project(name: "粗剪片",
                         nodes: [sbForCut, shotVid, shotAudio])
let rough = TimelineFactory.roughCut(project: cutProject)
check("rough cut video clips sequential",
      rough.tracks[0].clips.count == 2
      && rough.tracks[0].clips[0].start == 0
      && rough.tracks[0].clips[1].start == 6
      && rough.duration == 10)
check("rough cut dialogue subtitles",
      TimelineOps.subtitleClips(rough).map { $0.text } == ["给你，水。", "谢谢"]
      && TimelineOps.subtitleClips(rough)[1].start == 6)
check("rough cut matched audio on voice track",
      rough.tracks[1].clips.count == 1
      && rough.tracks[1].clips[0].sourceFile == "a1.caf"
      && rough.tracks[1].clips[0].start == 0)
check("rough cut placeholder keeps timing",
      rough.tracks[0].clips[1].sourceURL == nil
      && rough.tracks[0].clips[1].duration == 4)
// Rough cut without storyboard: video nodes in canvas order.
let looseProject = Project(name: "散片", nodes: [
    CanvasNode(kind: .video, title: "下", prompt: "p", x: 40, y: 600,
               duration: 5, resultURL: "https://example.com/2.mp4"),
    CanvasNode(kind: .video, title: "上", prompt: "p", x: 40, y: 60,
               duration: 5, resultURL: "https://example.com/1.mp4"),
])
let looseCut = TimelineFactory.roughCut(project: looseProject)
check("rough cut loose videos ordered",
      looseCut.tracks[0].clips.map { $0.title } == ["上", "下"])
// Append single nodes: image still 3s, audio estimate, subject rejected.
var appendDoc = TimelineDoc.default
let imgNode = CanvasNode(kind: .image, title: "首帧", prompt: "p",
                         x: 40, y: 60, resultURL: "https://example.com/i.jpg")
appendDoc = TimelineFactory.appending(node: imgNode, project: looseProject,
                                      to: appendDoc)
check("append image still 3s", appendDoc.tracks[0].clips.count == 1
      && appendDoc.tracks[0].clips[0].duration == 3)
let subjectNode2 = CanvasNode(kind: .subject, title: "少年", x: 0, y: 0)
check("append subject rejected",
      TimelineFactory.appending(node: subjectNode2, project: looseProject,
                                to: appendDoc).clipCount == appendDoc.clipCount)
check("speech duration estimate",
      TimelineFactory.estimateSpeechDuration("") == 3
      && TimelineFactory.estimateSpeechDuration("给你，水。") >= 1.5)
// Dialogue subtitles retimed onto existing video clips.
let retimed = TimelineFactory.subtitlesFromDialogue(
    project: cutProject, doc: rough)
check("subtitles from dialogue retimed",
      TimelineOps.subtitleClips(retimed).count == 2
      && TimelineOps.subtitleClips(retimed)[0].duration == 6)
// Timeline persists inside Project; old JSON without timeline decodes.
var projWithTimeline = cutProject
projWithTimeline.timeline = rough
if let data = try? enc.encode([projWithTimeline]),
   let back = try? dec.decode([Project].self, from: data), let p = back.first {
    check("timeline project round-trip", p.timeline == rough)
} else {
    check("timeline project round-trip", false)
}
if let data = legacyJSON.data(using: .utf8),
   let back = try? dec.decode([Project].self, from: data), let p = back.first {
    check("migration timeline defaults", p.timeline.tracks.count == 4
          && p.timeline.clipCount == 0 && p.timeline.aspectRatio == "9:16")
} else {
    check("migration timeline decode", false)
}
// Agent timeline tools end-to-end.
var ws3 = AgentWorkspace(projects: [cutProject],
                         currentProjectID: cutProject.id)
let inspectTl = ws3.execute(toolCall("inspect_timeline", "{}"))
check("tool inspect_timeline", inspectTl.ok
      && inspectTl.contentForModel.contains("主视频"))
let roughTool = ws3.execute(toolCall("timeline_rough_cut", "{}"))
check("tool timeline_rough_cut", roughTool.ok
      && ws3.projects[0].timeline.clipCount == rough.clipCount)
let addTool = ws3.execute(toolCall("add_to_timeline",
    #"{"node":"镜头1 视频"}"#))
check("tool add_to_timeline node", addTool.ok
      && ws3.projects[0].timeline.tracks[0].clips.count == 3)
check("tool add_to_timeline all_shots",
      ws3.execute(toolCall("add_to_timeline", #"{"all_shots":true}"#)).ok)
let exportTool = ws3.execute(toolCall("export_timeline", "{}"))
check("tool export_timeline triggers", exportTool.ok
      && exportTool.exportProjectID == cutProject.id)
check("tool export_timeline gated", AgentTools.isGated("export_timeline"))
var wsEmpty = AgentWorkspace(projects: [Project(name: "空")],
                             currentProjectID: nil)
wsEmpty.currentProjectID = wsEmpty.projects[0].id
check("tool export empty timeline fails",
      !wsEmpty.execute(toolCall("export_timeline", "{}")).ok)
check("route timeline", AssistantFlow.isToolRequest("把镜头拼片粗剪一下"))
check("route export film", AssistantFlow.isToolRequest("导出成片"))


// ---- Phase 4: channels / pricing / generation params ----
// Channel decode: missing fields default, apiKeyRef re-derived,
// unknown protocol sanitized, and NO key material in the JSON shape.
let channelJSON = """
[{"id":"55555555-5555-5555-5555-555555555555","name":"旧渠道",
  "baseURL":"https://example.com/v1","protocolKind":"weird",
  "prices":[{"model":"img-1","kind":"image","unitPrice":0.5}]}]
"""
if let data = channelJSON.data(using: .utf8),
   let decoded = try? JSONDecoder().decode([ModelChannel].self, from: data),
   let ch = decoded.first {
    check("channel decode defaults", ch.enabled && ch.textModel.isEmpty
          && ch.prices.count == 1 && ch.prices[0].currency == "CNY"
          && ch.prices[0].per == "image")
    check("channel apiKeyRef derived",
          ch.apiKeyRef == "channel-55555555-5555-5555-5555-555555555555")
    check("channel protocol sanitized", ch.protocolKind == "openai")
} else {
    check("channel decode", false)
}
// Migration shape: legacy single config -> 我的反代 channel 1.
let migrated = ChannelMigration.migratedChannel(
    baseURL: "https://muse.7myz.cn/v1", textModel: "muse-spark",
    imageModel: "muse-image-2.0", videoModel: "muse-video-2.0",
    audioModel: "")
check("migration channel shape", migrated.name == "我的反代"
      && migrated.textModel == "muse-spark"
      && migrated.imageModel == "muse-image-2.0"
      && migrated.apiKeyRef == ModelChannel.keyRef(for: migrated.id)
      && migrated.prices.isEmpty)
if let data = try? JSONEncoder().encode([migrated]),
   let text = String(data: data, encoding: .utf8) {
    check("channel JSON has ref not key",
          text.contains("apiKeyRef") && !text.contains("apiKey\":"))
} else {
    check("channel JSON encode", false)
}
// Presets sanity: unique ids, known URLs only where filled, protocols valid.
check("preset ids unique",
      Set(ChannelPresets.all.map { $0.id }).count == ChannelPresets.all.count)
check("preset protocols valid", ChannelPresets.all.allSatisfy {
    ModelChannel.protocols.contains($0.protocolKind)
})
check("preset urls https or empty", ChannelPresets.all.allSatisfy {
    $0.baseURL.isEmpty || $0.baseURL.hasPrefix("https://")
})
check("preset muse proxy first",
      ChannelPresets.all.first?.id == "muse-proxy"
      && ChannelPresets.all.first?.makeChannel().imageModel == "muse-image-2.0")
// Pricing math: per-image + per-second + per-1k-tokens.
var pricedChannel = ModelChannel(
    name: "测试渠道", baseURL: "https://example.com/v1",
    textModel: "txt-1", imageModel: "img-1", videoModel: "vid-1")
pricedChannel.prices = [
    ModelPrice(model: "img-1", kind: "image", unitPrice: 0.5),
    ModelPrice(model: "vid-1", kind: "video", unitPrice: 0.3, per: "second"),
    ModelPrice(model: "txt-1", kind: "text", unitPrice: 2, per: "1k_tokens"),
]
let priced = Pricing.estimate(images: 4, videos: 2, avgSeconds: 6,
                              textTokens: 5000, channel: pricedChannel)
check("pricing amount math",
      priced.amount != nil && approx(priced.amount!, 4 * 0.5 + 2 * 6 * 0.3 + 10))
check("pricing no unknown when fully priced", priced.unknown.isEmpty)
check("pricing currency", priced.currency == "CNY"
      && Pricing.formatMoney(1.5, currency: "CNY") == "¥1.50"
      && Pricing.formatMoney(1.5, currency: "USD") == "$1.50")
// Partial pricing: priced part summed, unpriced kind listed unknown.
var partialChannel = pricedChannel
partialChannel.prices = [ModelPrice(model: "img-1", kind: "image",
                                    unitPrice: 1)]
let partial = Pricing.estimate(images: 2, videos: 1, avgSeconds: 6,
                               channel: partialChannel)
check("pricing partial amount + unknown",
      partial.amount == 2 && partial.unknown.count == 1
      && partial.unknown[0].contains("vid-1"))
// No price table / no channel: amount nil, fallback estimate labelled.
let unpriced = Pricing.estimate(images: 1, videos: 1, avgSeconds: 6,
                                channel: migrated)
check("pricing fallback estimate", unpriced.amount == nil
      && unpriced.lines.first?.contains("估算") == true
      && unpriced.unknown.count == 2)
let noChannel = Pricing.estimate(images: 0, videos: 0, avgSeconds: 6,
                                 channel: nil)
check("pricing empty batch", noChannel.amount == nil
      && noChannel.unknown.isEmpty)
check("pricing node line priced",
      Pricing.nodeLine(kind: "image", count: 3, seconds: 6,
                       channel: pricedChannel).contains("¥1.50"))
check("pricing node line unpriced",
      Pricing.nodeLine(kind: "video", count: 1, seconds: 6,
                       channel: migrated).contains("未设单价"))
// ParamCompat sanitize + size mapping.
check("param aspect sanitize",
      ParamCompat.sanitizeAspect("2:3") == "2:3"
      && ParamCompat.sanitizeAspect("9：16") == "9:16"
      && ParamCompat.sanitizeAspect("bogus") == "9:16")
check("param image size sanitize",
      ParamCompat.sanitizeImageSize("4k") == "4K"
      && ParamCompat.sanitizeImageSize("3K") == "2K")
check("param clamps", ParamCompat.clampCount(0) == 1
      && ParamCompat.clampCount(99) == 9
      && ParamCompat.clampVideoSeconds(1) == 4
      && ParamCompat.clampVideoSeconds(99) == 30)
check("param size string 9:16 2K",
      ParamCompat.sizeString(imageSize: "2K", aspect: "9:16") == "1152x2048")
check("param size string 16:9 1K",
      ParamCompat.sizeString(imageSize: "1K", aspect: "16:9") == "1024x576")
check("param size string square 0.5K",
      ParamCompat.sizeString(imageSize: "0.5K", aspect: "1:1") == "512x512")
check("param reference/camera sanitize",
      ParamCompat.sanitizeReferenceMode("first_last") == "first_last"
      && ParamCompat.sanitizeReferenceMode("bogus") == "reference"
      && ParamCompat.sanitizeCameraMove("推近") == "推近"
      && ParamCompat.sanitizeCameraMove("乱晃") == "")
check("param camera suffix",
      ParamCompat.cameraPromptSuffix(move: "推近", focalLength: "35mm")
          .contains("运镜：推近")
      && ParamCompat.cameraPromptSuffix(move: "", focalLength: "").isEmpty)
// Node params round-trip + old JSON defaults.
let paramNode = CanvasNode(
    kind: .video, title: "参数节点", prompt: "p", x: 0, y: 0,
    imageSize: "4K", count: 99, seed: 42, negativePrompt: "模糊",
    referenceMode: "first_last", lastFrameFile: "last.jpg",
    cameraMove: "环绕", focalLength: "50mm f/2",
    resultURLs: ["https://example.com/b.jpg"])
check("node params clamped on init", paramNode.count == 9)
if let data = try? enc.encode([Project(name: "参数", nodes: [paramNode])]),
   let back = try? dec.decode([Project].self, from: data),
   let n = back.first?.nodes.first {
    check("node params round-trip", n.imageSize == "4K" && n.count == 9
          && n.seed == 42 && n.negativePrompt == "模糊"
          && n.referenceMode == "first_last"
          && n.lastFrameFile == "last.jpg" && n.cameraMove == "环绕"
          && n.focalLength == "50mm f/2" && n.resultURLs.count == 1)
} else {
    check("node params round-trip", false)
}
if let data = legacyJSON.data(using: .utf8),
   let back = try? dec.decode([Project].self, from: data),
   let n = back.first?.nodes.first {
    check("migration node params default", n.imageSize == "2K"
          && n.count == 1 && n.seed == nil && n.negativePrompt.isEmpty
          && n.referenceMode == "reference" && n.lastFrameFile == nil
          && n.cameraMove.isEmpty && n.resultURLs.isEmpty
          && n.allResultURLs == ["https://example.com/a.jpg"])
} else {
    check("migration node params decode", false)
}
// Quote tool uses channel pricing; unpriced kinds surface as unknown.
var wsQuote = AgentWorkspace(projects: [Project(name: "报价")],
                             currentProjectID: nil,
                             channel: pricedChannel)
wsQuote.currentProjectID = wsQuote.projects[0].id
let quoteToolPriced = wsQuote.execute(toolCall(
    "quote_estimate", #"{"images":2,"videos":1,"avg_video_seconds":10}"#))
check("tool quote priced", quoteToolPriced.ok
      && quoteToolPriced.summary.contains("¥4.00")
      && quoteToolPriced.contentForModel.contains("estimated_amount"))
var wsQuote2 = AgentWorkspace(projects: [Project(name: "报价2")],
                              currentProjectID: nil, channel: migrated)
wsQuote2.currentProjectID = wsQuote2.projects[0].id
let quoteTool2 = wsQuote2.execute(toolCall(
    "quote_estimate", #"{"images":1,"videos":1}"#))
check("tool quote unpriced unknown listed", quoteTool2.ok
      && quoteTool2.summary.contains("未计价"))
check("route channel question", AssistantFlow.isToolRequest("现在用的什么渠道"))
check("route price question", AssistantFlow.isToolRequest("生成这些要多少钱"))


// Phase 5: media math, CRC/zip, package + desktop interop,
// favorite/history, new agent tools.
let gridRects = MediaMath.gridSplitRects(
    cols: 3, rows: 3, size: CGSize(width: 901, height: 602))
check("grid 9 tiles", gridRects.count == 9)
check("grid covers exactly",
      gridRects.first?.minX == 0 && gridRects.first?.minY == 0
      && gridRects.last?.maxX == 901 && gridRects.last?.maxY == 602)
var gridOverlap = false
for i in gridRects.indices {
    for j in gridRects.indices where j > i {
        let inter = gridRects[i].intersection(gridRects[j])
        if inter.width > 0.5 && inter.height > 0.5 { gridOverlap = true }
    }
}
check("grid tiles do not overlap", !gridOverlap)
check("grid presets", MediaMath.gridDimensions(tiles: 25).cols == 5
      && MediaMath.gridDimensions(tiles: 4).rows == 2
      && MediaMath.gridSplitRects(cols: 0, rows: 2,
                                  size: CGSize(width: 10, height: 10)).isEmpty)
let crop916 = MediaMath.cropRect(size: CGSize(width: 1600, height: 900),
                                 aspect: 9.0 / 16.0)
check("crop rect 9:16 centered",
      approx(Double(crop916.width / crop916.height), 9.0 / 16.0, 0.01)
      && approx(Double(crop916.midX), 800, 1))
check("crop rect free is full",
      MediaMath.cropRect(size: CGSize(width: 100, height: 50),
                         aspect: nil) == CGRect(x: 0, y: 0, width: 100, height: 50))
let clampedCrop = MediaMath.clampCropRect(
    CGRect(x: -50, y: 900, width: 400, height: 400),
    in: CGSize(width: 800, height: 600), aspect: 1)
check("clamp crop inside bounds",
      clampedCrop.minX >= 0 && clampedCrop.minY >= 0
      && clampedCrop.maxX <= 800 && clampedCrop.maxY <= 600
      && approx(Double(clampedCrop.width), Double(clampedCrop.height), 1))
check("color identity", ColorAdjustParams.identity.isIdentity)
let wildColor = ColorAdjustParams(brightness: 9, contrast: 0,
                                  saturation: -3, temperature: 5).clamped()
check("color clamped", wildColor.brightness == 0.5
      && wildColor.contrast == 0.5 && wildColor.saturation == 0
      && wildColor.temperature == 1 && !wildColor.isIdentity)
check("color kelvin warm lower",
      ColorAdjustParams(temperature: 1).temperatureKelvin < 6500
      && ColorAdjustParams(temperature: -1).temperatureKelvin > 6500)
check("compare fraction clamped",
      MediaMath.compareFraction(x: -10, width: 100) == 0
      && MediaMath.compareFraction(x: 250, width: 100) == 1
      && MediaMath.compareFraction(x: 25, width: 100) == 0.25)
check("panorama clamps", MediaMath.clampYaw(270) == -90
      && MediaMath.clampYaw(-270) == 90
      && MediaMath.clampPitch(120) == 85
      && MediaMath.clampFOV(999) == 120)
let panoRects = MediaMath.panoramaDirectionRects(
    size: CGSize(width: 3600, height: 1800))
check("panorama four directions inside",
      panoRects.count == 4
      && panoRects.map { $0.label } == ["前", "右", "后", "左"]
      && panoRects.allSatisfy {
          $0.rect.minX >= 0 && $0.rect.maxX <= 3600
              && $0.rect.minY >= 0 && $0.rect.maxY <= 1800
              && $0.rect.width > 0
      })
check("transform net turns",
      ImageTransformOp.netQuarterTurns([.rotateRight, .rotateRight,
                                        .rotateLeft]) == 1
      && ImageTransformOp.netQuarterTurns([.flipHorizontal]) == 0)
check("history append dedupe cap",
      HistoryLogic.appending(previous: "b", to: ["a", "b"]) == ["a", "b"]
      && HistoryLogic.appending(previous: nil, to: ["a"]) == ["a"]
      && HistoryLogic.appending(previous: "x",
                                to: (0..<20).map { "u\($0)" }).count
          == HistoryLogic.cap)

check("crc32 known vector",
      CRC32.checksum(Data("123456789".utf8)) == 0xCBF43926)
check("crc32 empty", CRC32.checksum(Data()) == 0)
let zipData = ZipArchive.write(entries: [
    ZipArchive.Entry(name: "manifest.json", data: Data("{}".utf8)),
    ZipArchive.Entry(name: "assets/图-1.jpg",
                     data: Data([0xFF, 0xD8, 0x00, 0x01, 0x02])),
    ZipArchive.Entry(name: "project.json",
                     data: Data("{\"hello\":\"世界\"}".utf8)),
])
check("zip magic", ZipArchive.isZip(zipData))
if let entries = ZipArchive.read(zipData) {
    check("zip roundtrip names", entries.map { $0.name }
          == ["manifest.json", "assets/图-1.jpg", "project.json"])
    check("zip roundtrip bytes",
          entries[1].data == Data([0xFF, 0xD8, 0x00, 0x01, 0x02])
          && String(data: entries[2].data, encoding: .utf8)
              == "{\"hello\":\"世界\"}")
} else {
    check("zip roundtrip", false)
}
check("zip garbage rejected", ZipArchive.read(Data("not a zip".utf8)) == nil)

let manifest = PackageManifest(projectName: "测试片", nodeCount: 3,
                               subjectCount: 1,
                               assetFiles: ["assets/a.jpg"])
if let data = PackageManifest.encode(manifest),
   let back = PackageManifest.decode(data) {
    check("manifest roundtrip", back.projectName == "测试片"
          && back.nodeCount == 3 && back.assetFiles == ["assets/a.jpg"]
          && back.format == "beeftv-mobile-project")
} else {
    check("manifest roundtrip", false)
}

// Package export/import with a real refs file on disk.
let pkgTmp = FileManager.default.temporaryDirectory
    .appendingPathComponent("beeftv-pkg-test-\(UUID().uuidString)",
                            isDirectory: true)
try? FileManager.default.createDirectory(
    at: pkgTmp, withIntermediateDirectories: true)
try? Data([1, 2, 3, 4]).write(
    to: pkgTmp.appendingPathComponent("local-1.jpg"))
var pkgNode = CanvasNode(kind: .image, title: "首帧", prompt: "废墟",
                         x: 40, y: 60, status: .done,
                         resultURL: "https://example.com/a.jpg",
                         favorite: true,
                         historyURLs: ["https://example.com/old.jpg"],
                         localResultFile: "local-1.jpg")
pkgNode.progress = 100
let pkgProject = Project(name: "工程包测试", nodes: [pkgNode])
if let json = try? ProjectPackage.exportJSON(project: pkgProject),
   let imported = try? ProjectPackage.importProject(
       data: json, refsDir: pkgTmp) {
    check("package json import", imported.kind == "手机工程包"
          && imported.project.nodes.count == 1
          && imported.project.id != pkgProject.id
          && imported.project.nodes[0].id != pkgNode.id
          && imported.project.nodes[0].favorite
          && imported.project.nodes[0].historyURLs
              == ["https://example.com/old.jpg"])
} else {
    check("package json import", false)
}
if let zip = try? ProjectPackage.exportZip(project: pkgProject,
                                           refsDir: pkgTmp),
   let imported = try? ProjectPackage.importProject(
       data: zip, refsDir: pkgTmp),
   let restored = imported.project.nodes.first?.localResultFile {
    check("package zip restores assets", imported.restoredFiles == 1
          && restored != "local-1.jpg"
          && FileManager.default.fileExists(
              atPath: pkgTmp.appendingPathComponent(restored).path))
} else {
    check("package zip restores assets", false)
}
try? FileManager.default.removeItem(at: pkgTmp)

// Desktop mapping round-trip: ours -> desktop envelope -> ours.
let deskSubject = SubjectCard(name: "少年", kind: "角色", desc: "短发")
var deskGroup = CanvasNode(kind: .group, title: "第一幕", x: 0, y: 0,
                           groupW: 700, groupH: 500)
var deskImg = CanvasNode(kind: .image, title: "镜头1 首帧",
                         prompt: "废墟少年", x: 40, y: 80,
                         status: .done,
                         resultURL: "https://example.com/1.jpg",
                         favorite: true)
deskImg.groupID = deskGroup.id
var deskVid = CanvasNode(kind: .video, title: "镜头1 视频",
                         prompt: "推近", x: 320, y: 80, duration: 8)
deskVid.groupID = deskGroup.id
let deskBoard = CanvasNode(
    kind: .storyboard, title: "分镜表", x: 40, y: 420,
    shots: [Shot(no: 1, visual: "废墟", dialogue: "走吧",
                 imagePrompt: "少年", videoPrompt: "推近", duration: 6)],
    scriptText: "剧本正文")
let deskSubjectNode = CanvasNode(kind: .subject, title: "少年",
                                 prompt: "短发", x: 620, y: 420,
                                 subjectID: deskSubject.id)
deskGroup.collapsed = false
let deskProject = Project(
    name: "桌面互通", nodes: [deskGroup, deskImg, deskVid, deskBoard,
                             deskSubjectNode],
    connections: [Connection(from: deskImg.id, to: deskVid.id)],
    subjects: [deskSubject])
let deskDict = DesktopMapping.desktopExportFileDict(project: deskProject)
check("desktop envelope shape",
      deskDict["app"] as? String == "infinite-canvas"
      && (deskDict["version"] as? NSNumber)?.intValue == 4)
if let deskData = try? JSONSerialization.data(withJSONObject: deskDict),
   let deskObj = try? JSONSerialization.jsonObject(with: deskData),
   let canvas = DesktopMapping.parseDesktopCanvas(deskObj) {
    let kinds = canvas.nodes.map { $0.kind }
    check("desktop roundtrip kinds", kinds.contains(.group)
          && kinds.contains(.image) && kinds.contains(.video)
          && kinds.contains(.storyboard) && kinds.contains(.subject))
    let img = canvas.nodes.first { $0.title == "镜头1 首帧" }
    let vid = canvas.nodes.first { $0.title == "镜头1 视频" }
    check("desktop roundtrip fields", img?.prompt == "废墟少年"
          && img?.resultURL == "https://example.com/1.jpg"
          && img?.favorite == true && vid?.duration == 8)
    check("desktop roundtrip connection + group",
          canvas.connections.count == 1
          && img?.groupID != nil && img?.groupID == vid?.groupID)
    let board = canvas.nodes.first { $0.kind == .storyboard }
    check("desktop roundtrip shots", board?.shots.count == 1
          && board?.shots.first?.visual == "废墟"
          && board?.shots.first?.dialogue == "走吧")
    check("desktop roundtrip subject", canvas.subjects.count == 1
          && canvas.subjects.first?.name == "少年")
} else {
    check("desktop roundtrip", false)
}
// Group template file shape + parse.
let groupDict = DesktopMapping.groupTemplateDict(
    title: "第一幕", group: deskGroup, members: [deskImg, deskVid],
    connections: deskProject.connections,
    subjects: deskProject.subjects)
check("group template envelope",
      groupDict["format"] as? String == "beeftv-group-template"
      && (groupDict["version"] as? NSNumber)?.intValue == 1)
if let groupData = try? JSONSerialization.data(withJSONObject: groupDict),
   let canvas = try? ProjectPackage.importGroup(data: groupData) {
    check("group template parse", canvas.nodes.count == 3
          && canvas.connections.count == 1
          && canvas.nodes.filter { $0.groupID != nil }.count == 2)
} else {
    check("group template parse", false)
}
// Tolerant desktop import: unknown types degrade, storageKey resolves.
let foreign: [String: Any] = [
    "title": "外来画布",
    "nodes": [
        ["id": "n1", "type": "image", "title": "图",
         "position": ["x": 10, "y": 20],
         "metadata": ["prompt": "猫", "storageKey": "image:abc",
                      "size": "16:9"]],
        ["id": "n2", "type": "director", "title": "导演台",
         "position": ["x": 300, "y": 20], "metadata": [:]],
        ["id": "n3", "type": "markdown", "title": "笔记",
         "position": ["x": 10, "y": 300],
         "metadata": ["content": "# 标题"]],
    ],
    "connections": [["id": "c1", "fromNodeId": "n1", "toNodeId": "n3"]],
]
if let canvas = DesktopMapping.parseDesktopCanvas(
    foreign, assetPathForStorageKey: { key in
        key == "image:abc" ? "restored.jpg" : nil
    }) {
    check("desktop tolerant import", canvas.nodes.count == 3
          && canvas.nodes[0].localResultFile == "restored.jpg"
          && canvas.nodes[0].aspectRatio == "16:9"
          && canvas.nodes[1].kind == .director
          && canvas.nodes[2].kind == .markdown
          && canvas.connections.count == 1)
} else {
    check("desktop tolerant import", false)
}

// Desktop JSON must not be swallowed by the tolerant mobile decoder.
if let deskData = try? JSONSerialization.data(withJSONObject: deskDict),
   let imported = try? ProjectPackage.importProject(
       data: deskData, refsDir: FileManager.default.temporaryDirectory) {
    check("desktop json import kind", imported.kind == "桌面画布"
          && imported.project.nodes.count == 5)
} else {
    check("desktop json import kind", false)
}
if let groupData = try? JSONSerialization.data(withJSONObject: groupDict),
   let imported = try? ProjectPackage.importProject(
       data: groupData, refsDir: FileManager.default.temporaryDirectory) {
    check("group json import kind", imported.kind == "分组模板"
          && imported.project.nodes.count == 3)
} else {
    check("group json import kind", false)
}

// Favorite/history/localResult decode from pre-Phase-5 JSON.
let prePhase5JSON = """
[{"id":"\(UUID().uuidString)","name":"旧项目","nodes":[
 {"id":"\(UUID().uuidString)","kind":"image","title":"旧图","prompt":"p",
  "x":40,"y":60,"aspectRatio":"9:16","duration":6,"generateAudio":true,
  "status":"done","progress":100,
  "resultURL":"https://example.com/a.jpg",
  "createdAt":"2026-12-22T00:00:00Z"}],
 "connections":[],"createdAt":"2026-12-22T00:00:00Z",
 "updatedAt":"2026-12-22T00:00:00Z"}]
"""
if let data = prePhase5JSON.data(using: .utf8),
   let back = try? dec.decode([Project].self, from: data),
   let node = back.first?.nodes.first {
    check("migration favorite/history defaults", !node.favorite
          && node.historyURLs.isEmpty && node.localResultFile == nil
          && node.hasResult)
} else {
    check("migration favorite/history decode", false)
}

// New agent tools execute + routing.
var ws5 = AgentWorkspace(projects: [pkgProject],
                         currentProjectID: pkgProject.id)
let favTool = ws5.execute(toolCall(
    "set_favorite", #"{"node":"首帧","favorite":false}"#))
check("tool set_favorite", favTool.ok
      && ws5.projects[0].nodes[0].favorite == false)
let exportToolPkg = ws5.execute(toolCall("export_project", "{}"))
check("tool export_project", exportToolPkg.ok
      && exportToolPkg.packageProjectID == pkgProject.id)
let subjectTool = ws5.execute(toolCall(
    "save_to_subject", #"{"node":"首帧"}"#))
check("tool save_to_subject", subjectTool.ok
      && subjectTool.subjectSaveNodeID == pkgNode.id)
check("route export/favorite/assets",
      AssistantFlow.isToolRequest("把这个项目导出成工程包")
      && AssistantFlow.isToolRequest("收藏镜头1首帧")
      && AssistantFlow.isToolRequest("看看资产库")
      && AssistantFlow.isToolRequest("把这张存为主体卡"))

// MARK: Phase 6 skills / workflows / cases

// Builtin skill catalog shape.
check("skills builtin count", SkillCatalog.builtin.count == 25)
check("skills unique ids",
      Set(SkillCatalog.builtin.map { $0.id }).count == 25)
check("skills categories",
      Set(SkillCatalog.builtin.map { $0.category })
          == Set(SkillCatalog.categories))
check("skills per category >= 3", SkillCatalog.categories.allSatisfy { cat in
    SkillCatalog.builtin.filter { $0.category == cat }.count >= 3
})
check("skills prompts real", SkillCatalog.builtin.allSatisfy {
    $0.builtin && $0.enabled && !$0.tags.isEmpty && !$0.desc.isEmpty
        && $0.systemPrompt.count >= 100 && $0.systemPrompt.count <= 300
})

// Builtin workflows: shape, valid keys, instantiation with offset.
check("workflows builtin count", WorkflowCatalog.builtin.count == 8)
check("workflows unique ids",
      Set(WorkflowCatalog.builtin.map { $0.id }).count == 8)
check("workflows keys valid", WorkflowCatalog.builtin.allSatisfy { wf in
    let keys = Set(wf.nodes.map { $0.key })
    return wf.nodes.count >= 4 && keys.count == wf.nodes.count
        && wf.connections.allSatisfy {
            keys.contains($0.from) && keys.contains($0.to) && $0.from != $0.to
        }
})
if let viral = WorkflowCatalog.builtin.first(where: { $0.id == "wf-viral-clone" }) {
    let (group, members, conns) = viral.instantiate(offsetX: 1000, offsetY: 2000)
    check("workflow instantiate members",
          members.count == viral.nodes.count
              && conns.count == viral.connections.count
              && members.allSatisfy { $0.groupID == group.id }
              && Set(members.map { $0.id }).count == members.count)
    check("workflow instantiate offset",
          members.allSatisfy { $0.x >= 1000 && $0.y >= 2000 }
              && members.contains { $0.x == 1000 && $0.y == 2000 })
    check("workflow group frame contains members", members.allSatisfy {
        $0.x >= group.x && $0.y >= group.y
            && $0.x + 210 <= group.x + group.groupW + 0.001
            && $0.y + 250 <= group.y + group.groupH + 0.001
    })
    check("workflow instantiate idle",
          members.allSatisfy { $0.status == .idle && !$0.hasResult })
} else {
    check("workflow instantiate", false)
}
// Subject workflow: linking creates/reuses subject cards.
if let subjectWF = WorkflowCatalog.builtin.first(
    where: { $0.id == "wf-subject-consistency" }) {
    var (_, members, _) = subjectWF.instantiate(offsetX: 40, offsetY: 60)
    let created = SkillStore.linkSubjects(nodes: &members, existing: [])
    let subjectNode = members.first(where: { $0.kind == .subject })
    check("workflow subject linking",
          created.count == 1 && subjectNode?.subjectID == created.first?.id)
    var (_, members2, _) = subjectWF.instantiate(offsetX: 40, offsetY: 900)
    let created2 = SkillStore.linkSubjects(nodes: &members2, existing: created)
    check("workflow subject reuse",
          created2.isEmpty
              && members2.first(where: { $0.kind == .subject })?.subjectID
                  == created.first?.id)
} else {
    check("workflow subject linking", false)
}
// Storyboard template node carries its script text.
if let batchWF = WorkflowCatalog.builtin.first(
    where: { $0.id == "wf-storyboard-batch" }) {
    let (_, members, _) = batchWF.instantiate(offsetX: 0, offsetY: 0)
    check("workflow storyboard script",
          members.first(where: { $0.kind == .storyboard })?
              .scriptText.isEmpty == false)
} else {
    check("workflow storyboard script", false)
}

// Cases: 12 across 6 categories, workflow refs valid, ideas route
// to the discuss-first flow (not the tool loop).
check("cases count", CaseCatalog.builtin.count == 12)
check("cases categories",
      Set(CaseCatalog.builtin.map { $0.category })
          == Set(CaseCatalog.categories)
          && CaseCatalog.categories.allSatisfy { cat in
              CaseCatalog.builtin.filter { $0.category == cat }.count == 2
          })
check("cases workflow refs", CaseCatalog.builtin.allSatisfy { item in
    WorkflowCatalog.builtin.contains(where: { $0.id == item.workflowID })
        && !item.idea.isEmpty && !item.style.isEmpty
})
check("cases ideas discuss-first", CaseCatalog.builtin.allSatisfy {
    !AssistantFlow.isToolRequest($0.idea)
})
check("route skills/workflows/cases",
      AssistantFlow.isToolRequest("有什么技能可以用")
          && AssistantFlow.isToolRequest("套用爆款复刻工作流")
          && AssistantFlow.isToolRequest("看看案例库")
          && AssistantFlow.isToolRequest("运行分组")
          && AssistantFlow.isToolRequest("照着这个案例做"))

// SKILL.md parse / export roundtrip.
let skillMD = """
---
name: 我的钩子写法
description: 开场三秒抓人
category: 爆款复刻
tags: 钩子, 短视频
---

按钩子方法工作：开场先给冲突，第一句制造信息缺口，中段每15秒一个小钩子，结尾回收悬念。
"""
if let parsed = SkillStore.parseSkillMD(skillMD) {
    check("skillmd parse frontmatter",
          parsed.name == "我的钩子写法" && parsed.desc == "开场三秒抓人"
              && parsed.category == "爆款复刻"
              && parsed.tags == ["钩子", "短视频"] && !parsed.builtin
              && parsed.systemPrompt.contains("信息缺口"))
    let exported = SkillStore.exportSkillMD(parsed)
    let reparsed = SkillStore.parseSkillMD(exported)
    check("skillmd export roundtrip",
          reparsed?.name == parsed.name && reparsed?.desc == parsed.desc
              && reparsed?.category == parsed.category
              && reparsed?.tags == parsed.tags
              && reparsed?.systemPrompt == parsed.systemPrompt)
} else {
    check("skillmd parse frontmatter", false)
    check("skillmd export roundtrip", false)
}
let headingMD = "# 纪录片跟拍\n\n观察式机位，自然光，现场声优先，不摆拍。"
check("skillmd parse heading",
      SkillStore.parseSkillMD(headingMD)?.name == "纪录片跟拍"
          && SkillStore.parseSkillMD(headingMD)?.systemPrompt
              .contains("观察式") == true)
check("skillmd parse empty", SkillStore.parseSkillMD("  \n ") == nil)
check("skill slug", SkillStore.slug("My Skill_2") == "my-skill-2"
      && SkillStore.slug("电影感") == "电影感")

// Merge / enable / resolve.
let customOverride = SkillDef(
    id: "director-cinematic", name: "我的电影感", category: "导演风格",
    desc: "私人副本", systemPrompt: "按我的电影感工作。", builtin: false)
let mergedSkills = SkillStore.merged(
    builtin: SkillCatalog.builtin, custom: [customOverride],
    enabledIDs: ["director-cinematic", "viral-hook"])
check("skills merge override",
      mergedSkills.count == 25
          && mergedSkills.first(where: { $0.id == "director-cinematic" })?
              .name == "我的电影感"
          && mergedSkills.first(where: { $0.id == "director-cinematic" })?
              .enabled == true
          && mergedSkills.first(where: { $0.id == "viral-hook" })?
              .enabled == true
          && mergedSkills.first(where: { $0.id == "director-anime" })?
              .enabled == false)
check("skills toggling",
      SkillStore.toggling(id: "a", in: ["a"], enabled: false).isEmpty
          && SkillStore.toggling(id: "b", in: ["a"], enabled: true)
              == ["a", "b"])
check("skills find",
      SkillStore.find("电影感", in: SkillCatalog.builtin)?.id
          == "director-cinematic"
          && SkillStore.find("viral-hook", in: SkillCatalog.builtin)?.name
              == "钩子结构"
          && SkillStore.find("不存在的技能", in: SkillCatalog.builtin) == nil)
check("workflows find",
      SkillStore.findWorkflow("爆款复刻", in: WorkflowCatalog.builtin)?.id
          == "wf-viral-clone"
          && SkillStore.findWorkflow("首帧", in: WorkflowCatalog.builtin)?.id
              == "wf-firstframe-video")

// Template builder from canvas nodes (relative offsets, rewired).
let tplA = CanvasNode(kind: .image, title: "首帧", prompt: "图",
                      x: 300, y: 400)
let tplB = CanvasNode(kind: .video, title: "视频", prompt: "片",
                      x: 600, y: 400, duration: 8)
let tplGroup = CanvasNode(kind: .group, title: "组", x: 260, y: 330)
let builtTemplate = SkillStore.template(
    from: [tplGroup, tplB, tplA],
    connections: [Connection(from: tplA.id, to: tplB.id),
                  Connection(from: tplGroup.id, to: tplA.id)],
    name: "我的链")
check("template from nodes",
      builtTemplate.nodes.count == 2
          && builtTemplate.connections.count == 1
          && builtTemplate.nodes.first?.dx == 0
          && builtTemplate.nodes.first?.dy == 0
          && builtTemplate.nodes.last?.dx == 300
          && builtTemplate.nodes.last?.duration == 8
          && !builtTemplate.builtin)

// Wave planning: chain, parallel, diamond, text/done upstream,
// failed skip (transitive), running wait, cycle, done barrier.
func waveNode(_ kind: NodeKind, _ title: String,
              _ status: GenStatus = .idle) -> CanvasNode {
    CanvasNode(kind: kind, title: title, prompt: "p", x: 0, y: 0,
               status: status)
}
let wA = waveNode(.image, "A"), wB = waveNode(.video, "B")
let wC = waveNode(.audio, "C"), wD = waveNode(.video, "D")
let chainConns = [Connection(from: wA.id, to: wB.id),
                  Connection(from: wB.id, to: wC.id)]
check("waves chain",
      SkillStore.waves(nodes: [wA, wB, wC], connections: chainConns,
                       statuses: [:]) == [[wA.id], [wB.id], [wC.id]])
check("waves parallel",
      SkillStore.waves(nodes: [wA, wB, wC], connections: [],
                       statuses: [:]) == [[wA.id, wB.id, wC.id]])
let diamondConns = [Connection(from: wA.id, to: wB.id),
                    Connection(from: wA.id, to: wD.id),
                    Connection(from: wB.id, to: wC.id),
                    Connection(from: wD.id, to: wC.id)]
let diamondWaves = SkillStore.waves(
    nodes: [wA, wB, wC, wD], connections: diamondConns, statuses: [:])
check("waves diamond",
      diamondWaves.count == 3 && diamondWaves[0] == [wA.id]
          && Set(diamondWaves[1]) == [wB.id, wD.id]
          && diamondWaves[2] == [wC.id])
let wText = waveNode(.text, "梗概")
check("waves text upstream satisfied",
      SkillStore.waves(nodes: [wText, wA],
                       connections: [Connection(from: wText.id, to: wA.id)],
                       statuses: [:]) == [[wA.id]])
check("waves done upstream",
      SkillStore.waves(nodes: [wA, wB], connections: chainConns,
                       statuses: [wA.id: .done]) == [[wB.id]])
let failedWaves = SkillStore.waves(
    nodes: [wA, wB, wC], connections: chainConns,
    statuses: [wA.id: .failed])
let skipped = SkillStore.skippedDownstream(
    nodes: [wA, wB, wC], connections: chainConns,
    statuses: [wA.id: .failed])
check("waves failed skips downstream",
      failedWaves.isEmpty && skipped == [wB.id, wC.id])
check("waves running waits",
      SkillStore.waves(nodes: [wA, wB], connections: chainConns,
                       statuses: [wA.id: .running]).isEmpty
          && SkillStore.waitingOnRunning(
              nodes: [wA, wB], connections: chainConns,
              statuses: [wA.id: .running])
          && SkillStore.skippedDownstream(
              nodes: [wA, wB], connections: chainConns,
              statuses: [wA.id: .running]).isEmpty)
let cycleConns = [Connection(from: wA.id, to: wB.id),
                  Connection(from: wB.id, to: wA.id)]
check("waves cycle one wave",
      SkillStore.waves(nodes: [wA, wB], connections: cycleConns,
                       statuses: [:]).count == 1)
check("waves done barrier over failed",
      SkillStore.waves(
          nodes: [wA, wB, wC], connections: chainConns,
          statuses: [wA.id: .failed, wB.id: .done]) == [[wC.id]]
          && SkillStore.skippedDownstream(
              nodes: [wA, wB, wC], connections: chainConns,
              statuses: [wA.id: .failed, wB.id: .done]).isEmpty)

// Agent tools: list / apply skill / apply workflow / run workflow.
var ws6 = AgentWorkspace(projects: [pkgProject],
                         currentProjectID: pkgProject.id)
let listTool = ws6.execute(toolCall("list_skills", "{}"))
check("tool list_skills", listTool.ok
      && listTool.contentForModel.contains("电影感")
      && listTool.contentForModel.contains("爆款复刻"))
let applySkillTool = ws6.execute(toolCall(
    "apply_skill", #"{"skill":"电影感"}"#))
check("tool apply_skill", applySkillTool.ok
      && applySkillTool.appliedSkillID == "director-cinematic"
      && ws6.activeSkillID == "director-cinematic")
let clearSkillTool = ws6.execute(toolCall(
    "apply_skill", #"{"clear":true}"#))
check("tool apply_skill clear", clearSkillTool.ok
      && clearSkillTool.skillCleared && ws6.activeSkillID == nil)
check("tool apply_skill unknown",
      !ws6.execute(toolCall("apply_skill", #"{"skill":"不存在"}"#)).ok)
let nodesBefore = ws6.projects[0].nodes.count
let applyWFTool = ws6.execute(toolCall(
    "apply_workflow", #"{"workflow":"爆款复刻"}"#))
check("tool apply_workflow", applyWFTool.ok
      && ws6.projects[0].nodes.count == nodesBefore + 7
      && ws6.projects[0].nodes.contains(where: {
          $0.kind == .group && $0.title == "爆款复刻"
      }))
let applyWFNew = ws6.execute(toolCall(
    "apply_workflow",
    #"{"workflow":"产品UGC多语种","new_project":true,"project_name":"带货片"}"#))
check("tool apply_workflow new project", applyWFNew.ok
      && applyWFNew.createdProjectID != nil
      && ws6.projects[0].name == "带货片"
      && ws6.projects[0].nodes.count == 6)
check("tool run_workflow gated", AgentTools.isGated("run_workflow")
      && !AgentTools.isGated("apply_skill")
      && !AgentTools.isGated("apply_workflow")
      && !AgentTools.isGated("list_skills"))
let runWFTool = ws6.execute(toolCall(
    "run_workflow", #"{"group":"产品UGC多语种"}"#))
check("tool run_workflow group", runWFTool.ok
      && runWFTool.workflowRunProjectID == ws6.projects[0].id
      && runWFTool.workflowRunNodeIDs.count == 5)
check("tool run_workflow bad group",
      !ws6.execute(toolCall("run_workflow", #"{"group":"不存在"}"#)).ok)

// MARK: Phase 7 director / backend / MCP

// Director scene construction + template dressing.
let directorScene = DirectorScene.make(
    template: "咖啡馆", characterNames: ["少年", "陌生人"])
check("director make", directorScene.template == "咖啡馆"
      && directorScene.characters.count == 2
      && directorScene.characters[0].name == "少年"
      && directorScene.cameras.count == 2
      && !directorScene.props.isEmpty)
check("director templates", DirectorScene.templates.count == 7
      && DirectorScene.templates.allSatisfy {
          DirectorPalette.stageHex(for: $0).floor.hasPrefix("#")
      }
      && DirectorScene.make(template: "不存在",
                            characterNames: []).template == "客厅")
let redressed = DirectorOps.applyingTemplate(directorScene,
                                             template: "街道")
check("director template switch keeps cast",
      redressed.template == "街道"
      && redressed.characters.count == 2
      && redressed.props.contains(where: { $0.kind == "车" }))

// Director ops: add/move/rotate/remove character, prop, camera.
var dirOps = DirectorOps.addingCharacter(directorScene, name: "店员")
check("director add character", dirOps.characters.count == 3
      && dirOps.characters.last?.name == "店员")
let clerkID = dirOps.characters.last!.id
dirOps = DirectorOps.movingCharacter(dirOps, id: clerkID, x: 2, z: -2)
dirOps = DirectorOps.rotatingCharacter(dirOps, id: clerkID, degrees: 90)
check("director move/rotate character",
      dirOps.characters.last?.x == 2
      && dirOps.characters.last?.rotation == -90)
dirOps = DirectorOps.removingCharacter(dirOps, id: clerkID)
check("director remove character", dirOps.characters.count == 2)
dirOps = DirectorOps.addingProp(dirOps, kind: "树")
let treeID = dirOps.props.last!.id
dirOps = DirectorOps.movingProp(dirOps, id: treeID, x: -3, z: 1)
check("director prop ops", dirOps.props.last?.kind == "树"
      && dirOps.props.last?.x == -3)
dirOps = DirectorOps.removingProp(dirOps, id: treeID)
check("director remove prop",
      !dirOps.props.contains(where: { $0.id == treeID }))
dirOps = DirectorOps.addingCamera(dirOps, shotType: "特写")
check("director add camera", dirOps.cameras.count == 3
      && dirOps.cameras.last?.shotType == "特写")
let closeCamID = dirOps.cameras.last!.id
dirOps = DirectorOps.removingCamera(dirOps, id: closeCamID)
check("director remove camera", dirOps.cameras.count == 2)
let singleCam = DirectorOps.removingCamera(
    DirectorScene(cameras: [DirectorCamera(name: "唯一")]),
    id: UUID())
check("director keeps one camera", singleCam.cameras.count == 1)

// Shot type preset moves the camera to the preset distance.
let wideCam = directorScene.cameras[0]
let closeScene = DirectorOps.applyingShotType(
    directorScene, cameraID: wideCam.id, shotType: "特写")
let closeCam = closeScene.cameras[0]
let closeDistance = (closeCam.x * closeCam.x
                     + closeCam.z * closeCam.z).squareRoot()
check("director shot type preset", closeCam.shotType == "特写"
      && approx(closeDistance, 1.6, 0.01) && closeCam.fov == 40)

// Framing: centred character in frame + facing; far character out.
let frameScene = DirectorScene.make(template: "客厅",
                                    characterNames: ["少年"])
let frameCam = frameScene.cameras[0]
let framing = DirectorFramingMath.frame(scene: frameScene,
                                        camera: frameCam)
check("director framing centre", framing.count == 1
      && framing[0].inFrame && framing[0].facingCamera
      && framing[0].horizontalThird == "画面中央"
      && framing[0].rect.height > 0.2 && framing[0].rect.height < 1)
var offScene = frameScene
offScene.characters[0].x = 25
check("director framing out of frame",
      DirectorFramingMath.visible(scene: offScene,
                                  camera: frameCam).isEmpty)
var backScene = frameScene
backScene.characters[0].rotation = 0
check("director framing back to camera",
      DirectorFramingMath.frame(scene: backScene,
                                camera: frameCam)[0].facingCamera == false)

// Prompt + shot list exports carry template/shot/character.
let firstPrompt = DirectorExport.firstFramePrompt(
    scene: frameScene, camera: frameCam)
check("director first frame prompt", firstPrompt.contains("客厅")
      && firstPrompt.contains("全景") && firstPrompt.contains("少年"))
let shotList = DirectorExport.shotListText(scene: directorScene)
check("director shot list", shotList.contains("镜头1")
      && shotList.contains("镜头2") && shotList.contains("少年"))

// Scene JSON round-trip + tolerant decode + sanitizing.
let sceneJSON = directorScene.jsonString()
check("director json roundtrip",
      DirectorScene.from(json: sceneJSON) == directorScene)
check("director json garbage fallback",
      DirectorScene.from(json: "不是JSON").template == "客厅"
      && !DirectorScene.from(json: "").cameras.isEmpty)
var wildScene = directorScene
wildScene.characters[0].x = 1e9
wildScene.cameras[0].fov = 999
wildScene.duration = -5
let tamed = wildScene.sanitized()
check("director sanitized", tamed.characters[0].x == 30
      && tamed.cameras[0].fov == 100 && tamed.duration == 1)

// Director node kind + persistence (old JSON has no directorJSON).
check("director kind", NodeKind.director.label == "导演台"
      && NodeKind.director.icon == "cube.transparent"
      && !NodeKind.director.isGeneratable)
let directorNode = CanvasNode(
    kind: .director, title: "导演台", x: 40, y: 60,
    directorJSON: sceneJSON)
if let data = try? enc.encode([Project(name: "导演", nodes: [directorNode])]),
   let back = try? dec.decode([Project].self, from: data),
   let node = back.first?.nodes.first {
    check("director node roundtrip", node.kind == .director
          && node.directorJSON == sceneJSON)
} else {
    check("director node roundtrip", false)
}
let prePhase7JSON = """
[{"id":"\(UUID().uuidString)","name":"旧","nodes":[
 {"id":"\(UUID().uuidString)","kind":"image","title":"图","prompt":"p",
  "x":40,"y":60,"createdAt":"2026-12-22T00:00:00Z"}],
 "connections":[],"createdAt":"2026-12-22T00:00:00Z",
 "updatedAt":"2026-12-22T00:00:00Z"}]
"""
if let data = prePhase7JSON.data(using: .utf8),
   let back = try? dec.decode([Project].self, from: data),
   let node = back.first?.nodes.first {
    check("migration directorJSON default", node.directorJSON == "")
} else {
    check("migration directorJSON default", false)
}

// Backend capabilities / health decode + unavailable reasons.
let healthJSON = """
{"ok":true,"version":"1.0.0","auth_required":true,
 "capabilities":{"ffmpeg":true,"ffprobe":true,"whisper":false,
 "yt_dlp":false,"vision_review":true,"sync":true,"mcp":true}}
"""
if let health = try? JSONDecoder().decode(
    BackendHealth.self, from: Data(healthJSON.utf8)) {
    check("backend health decode", health.ok && health.authRequired
          && health.capabilities.ffmpeg
          && !health.capabilities.whisper
          && health.capabilities.visionReview
          && health.capabilities.summary.contains("FFmpeg"))
    check("backend unavailable reason",
          health.capabilities.unavailableReason(for: "upscale") == nil
          && health.capabilities.unavailableReason(
              for: "transcribe") != nil)
} else {
    check("backend health decode", false)
}
check("backend config normalize",
      BackendConfig(baseURL: "https://x.example/").normalizedBaseURL
          == "https://x.example"
      && BackendConfig().isConfigured == false)

// Backend error mapping (501 capability / 409 conflict / 401).
check("backend error 501", BackendError.from(status: 501, payload: [
        "error": "capability_missing", "capability": "whisper",
        "message": "没装"]) == .capabilityMissing(
            capability: "whisper", message: "没装"))
check("backend error 409", BackendError.from(status: 409, payload: [
        "error": "revision_conflict", "revision": 7,
        "message": "冲突"]) == .revisionConflict(
            serverRevision: 7, message: "冲突"))
check("backend error 401", BackendError.from(status: 401, payload: [
        "error": "unauthorized"]) == .unauthorized)

// Sync decision matrix.
check("sync decide push first",
      SyncLogic.decide(localRevision: 0, localDirty: true,
                       remoteRevision: nil) == .push)
check("sync decide up to date",
      SyncLogic.decide(localRevision: 3, localDirty: false,
                       remoteRevision: 3) == .upToDate)
check("sync decide push dirty",
      SyncLogic.decide(localRevision: 3, localDirty: true,
                       remoteRevision: 3) == .push)
check("sync decide pull",
      SyncLogic.decide(localRevision: 3, localDirty: false,
                       remoteRevision: 5) == .pull)
check("sync decide conflict",
      SyncLogic.decide(localRevision: 3, localDirty: true,
                       remoteRevision: 5) == .conflict)
check("sync dirty check",
      SyncLogic.isDirty(updatedAt: Date(), lastSyncedAt: nil)
      && !SyncLogic.isDirty(
          updatedAt: Date(timeIntervalSince1970: 100),
          lastSyncedAt: Date(timeIntervalSince1970: 200)))

// Transcript segments -> subtitle clips (offset/overlap/empty).
let segTrackID = UUID()
let segClips = SubtitleFactory.clips(from: [
    TranscriptSegment(start: 0, end: 2, text: "第一句"),
    TranscriptSegment(start: 1.5, end: 3.5, text: "第二句重叠"),
    TranscriptSegment(start: 4, end: 4, text: "坏段"),
    TranscriptSegment(start: 5, end: 6, text: "  "),
    TranscriptSegment(start: 6, end: 8, text: "第三句"),
], trackID: segTrackID, offset: 10)
check("segments to clips", segClips.count == 3
      && segClips[0].start == 10 && segClips[0].text == "第一句"
      && segClips[1].start == 12 && approx(segClips[1].duration, 1.5)
      && segClips[2].start == 16)
let subtitledDoc = SubtitleFactory.applying(
    segments: [TranscriptSegment(start: 0, end: 2, text: "你好")],
    to: TimelineDoc.default)
check("segments applying replaces track",
      TimelineOps.subtitleClips(subtitledDoc).count == 1
      && TimelineOps.subtitleClips(subtitledDoc)[0].text == "你好")

// MCP config export shape.
let mcpJSON = MCPConfigExport.json(
    baseURL: "https://beeftv.example/", token: "secret-token")
if let obj = (try? JSONSerialization.jsonObject(
        with: Data(mcpJSON.utf8))) as? [String: Any],
   let servers = obj["mcpServers"] as? [String: Any],
   let beeftv = servers["beeftv"] as? [String: Any],
   let headers = beeftv["headers"] as? [String: String] {
    check("mcp config shape",
          beeftv["url"] as? String == "https://beeftv.example/mcp"
          && beeftv["type"] as? String == "http"
          && headers["X-BeefTV-Token"] == "secret-token")
} else {
    check("mcp config shape", false)
}
check("mcp config placeholder",
      MCPConfigExport.json(baseURL: "", token: "")
          .contains("你的后端域名"))
if let serverData = try? JSONEncoder().encode(
    MCPServerConfig(name: "飞书", url: "https://x/mcp")),
   let serverBack = try? JSONDecoder().decode(
       MCPServerConfig.self, from: serverData) {
    check("mcp server config roundtrip", serverBack.name == "飞书"
          && serverBack.tokenRef.hasPrefix("mcp-")
          && serverBack.enabled)
} else {
    check("mcp server config roundtrip", false)
}

// Agent tools: create_director + inspect summary + mcp_call gating.
var ws7 = AgentWorkspace(projects: [Project(name: "导演片")],
                         currentProjectID: nil)
ws7.currentProjectID = ws7.projects[0].id
let directorTool = ws7.execute(toolCall(
    "create_director",
    #"{"template":"街道","characters":["少年","陌生人"]}"#))
check("tool create_director", directorTool.ok
      && ws7.projects[0].nodes.count == 1
      && ws7.projects[0].nodes[0].kind == .director
      && DirectorScene.from(
          json: ws7.projects[0].nodes[0].directorJSON)
          .characters.count == 2)
let inspectDirector = ws7.execute(toolCall("inspect_canvas", "{}"))
check("tool inspect director summary", inspectDirector.ok
      && inspectDirector.contentForModel.contains("街道")
      && inspectDirector.contentForModel.contains("少年"))
check("tool create_director bad template",
      !ws7.execute(toolCall(
          "create_director", #"{"template":"月球"}"#)).ok)
check("tool mcp_call gated", AgentTools.isGated("mcp_call")
      && !AgentTools.isGated("create_director"))
check("tool mcp_call unconfigured",
      !ws7.execute(toolCall(
          "mcp_call", #"{"server":"飞书","tool":"send"}"#)).ok)
ws7.mcpServerNames = ["飞书"]
let mcpTool = ws7.execute(toolCall(
    "mcp_call",
    #"{"server":"飞书","tool":"send_message","arguments":{"text":"hi"}}"#))
check("tool mcp_call configured", mcpTool.ok
      && mcpTool.mcpServerName == "飞书"
      && mcpTool.mcpToolName == "send_message"
      && (mcpTool.mcpArgumentsJSON ?? "").contains("hi"))
check("tool definitions phase7",
      AgentTools.allNames.contains("create_director")
      && AgentTools.allNames.contains("mcp_call")
      && AgentTools.definitions().count == AgentTools.allNames.count)



// 2.0.2 composer ratio picker + image attachments.
check("composer ratios set",
      ParamCompat.composerRatios.map { $0.value }
          == ["9:16", "16:9", "1:1", "3:4", "4:3", "21:9"]
      && ParamCompat.composerRatios.allSatisfy {
          ParamCompat.aspectOptions.contains($0.value)
              && !$0.label.isEmpty })
check("aspect display labels",
      ParamCompat.aspectDisplay("9:16") == "9:16 竖屏"
      && ParamCompat.aspectDisplay("16:9") == "16:9 横屏"
      && ParamCompat.aspectDisplay("21:9") == "21:9 电影"
      && ParamCompat.aspectDisplay("bogus") == "9:16 竖屏")
for (value, _) in ParamCompat.composerRatios {
    let size = ParamCompat.sizeString(imageSize: "2K", aspect: value)
    let dims = size.split(separator: "x").compactMap { Double($0) }
    let parts = value.split(separator: ":").compactMap { Double($0) }
    check("ratio size mapping \(value)",
          dims.count == 2 && parts.count == 2
              && abs(dims[0] / dims[1] - parts[0] / parts[1]) < 0.02)
}
check("timeline render 21:9",
      TimelineDoc(aspectRatio: "21:9").renderSize.width == 1280
      && TimelineDoc(aspectRatio: "16:9").renderSize.height == 720)

var attach = AttachmentState()
check("attachment add+dedupe",
      attach.add(["a.jpg", "b.jpg", "a.jpg", ""]) == 2
      && attach.count == 2)
check("attachment cap 8",
      attach.add((1...10).map { "f\($0).jpg" }) == 6
      && attach.isFull && attach.count == AttachmentState.maxCount)
attach.remove("a.jpg")
check("attachment remove", attach.count == 7
      && !attach.files.contains("a.jpg"))
attach.clear()
check("attachment clear", attach.count == 0 && !attach.isFull)

let outgoing202 = AssistantFlow.outgoingText(
    "拍耳机广告", styles: ["电影感"], ratio: "16:9", attachmentCount: 2)
check("outgoing includes ratio+attachments",
      outgoing202.contains("画幅要求：16:9 横屏")
      && outgoing202.contains("参考图：已附 2 张")
      && outgoing202.contains("风格要求：电影感"))
let exec202 = AssistantFlow.executionPrompt(
    plan: "【方案】广告", conversation: [], styles: [],
    ratio: "1:1", attachmentCount: 1)
check("execution prompt ratio+attachments",
      exec202.contains("画幅要求：1:1 方形")
      && exec202.contains("aspect_ratio 都填 1:1")
      && exec202.contains("1 张参考图"))
let conv202 = AssistantFlow.conversionPrompt(
    plan: "【方案】广告", conversation: [], styles: [],
    ratio: "21:9", attachmentCount: 3)
check("conversion prompt ratio+attachments",
      conv202.contains("画幅要求：21:9 电影")
      && conv202.contains("3 张参考图"))
let vision = AssistantFlow.visionContent(
    text: "看图", imageDataURLs: ["data:image/jpeg;base64,AAA", ""])
check("vision content parts",
      vision.count == 2
      && (vision[0]["type"] as? String) == "text"
      && (vision[1]["type"] as? String) == "image_url"
      && ((vision[1]["image_url"] as? [String: Any])?["url"] as? String)
          == "data:image/jpeg;base64,AAA")

var ws202 = AgentWorkspace(projects: [], currentProjectID: nil,
                           defaultAspect: "16:9",
                           referenceFiles: ["attach-1.jpg", "attach-2.jpg"])
check("workspace create_project ratio+refs",
      ws202.execute(toolCall("create_project",
                            #"{"name":"广告片"}"#)).ok
      && ws202.projects[0].aspectRatio == "16:9"
      && ws202.projects[0].timeline.aspectRatio == "16:9"
      && ws202.projects[0].subjects.first?.name == "参考主体"
      && ws202.projects[0].subjects.first?.refFiles.count == 2)
check("workspace create_node inherits ratio+ref",
      ws202.execute(toolCall("create_node",
          #"{"kind":"image","title":"镜头1 首帧","prompt":"耳机特写"}"#)).ok
      && ws202.projects[0].nodes[0].aspectRatio == "16:9"
      && ws202.projects[0].nodes[0].referenceFile == "attach-1.jpg"
      && ws202.projects[0].nodes[0].prompt.contains("@参考主体"))
check("workspace explicit aspect overrides",
      ws202.execute(toolCall("create_node",
          #"{"kind":"video","title":"镜头1 视频","prompt":"推近","aspect_ratio":"1:1"}"#)).ok
      && ws202.projects[0].nodes[1].aspectRatio == "1:1")
check("validAspect fallback",
      (try? AgentTools.validAspect(nil, fallback: "3:4")) == "3:4")

let proj202 = Project(name: "比例片", aspectRatio: "21:9")
let proj202Data = try! JSONEncoder().encode([proj202])
let proj202Back = try! JSONDecoder().decode(
    [Project].self, from: proj202Data)
check("project aspect persistence",
      proj202Back.first?.aspectRatio == "21:9")
let oldProjJSON = #"{"id":"\#(UUID().uuidString)","name":"旧片"}"#
let oldProj = try! JSONDecoder().decode(
    Project.self, from: Data(oldProjJSON.utf8))
check("old project aspect defaults", oldProj.aspectRatio == "9:16")


// ===== Parity audit domain A (merged 2.1.0) =====
// Domain A audit self-tests (assistant flow & agent tools,
// skills/workflows/cases, ratio/attachment flow).
// Coordinator: paste into Tests/main.swift before the final
// summary/exit. Uses only Core files in the selftest compile line
// (AssistantFlow, AgentTools, Skills, Models, Channels, Timeline,
// NodeExtras, Director, Backend, ProjectPackage, CanvasMath,
// MediaMath) and the existing check()/toolCall() helpers.

// A1. Plan detection: structure required, bare 方案/镜头 mention is chat.
check("A plan marker", AssistantFlow.looksLikePlan(
    "【方案】片名\n概念：钩子\n镜头大纲：镜头1"))
check("A plan structure without marker", AssistantFlow.looksLikePlan(
    "概念：一句话讲清钩子在哪，人物在废墟里找水。人物/世界：少年与小女孩。"
    + "镜头大纲：镜头1找水，镜头2脚步声，镜头3分水，镜头4反转。"
    + "时长/画幅：24秒，竖屏9:16。这个方向行吗？"))
check("A chat mentioning plan not plan", !AssistantFlow.looksLikePlan(
    "这个方案我觉得不错，镜头顺序也可以再想想，方案本身没有大问题，"
    + "镜头之间的衔接是关键，你先看看这个方案的镜头安排合不合理再说。"))

// A2. Routing: creative ideas not hijacked, explicit ops routed.
check("A route idea with case word stays discussion",
      !AssistantFlow.isToolRequest("做一部短剧，讲一个案例库管理员的故事"))
check("A route idea with skill word stays discussion",
      !AssistantFlow.isToolRequest("做一部短剧，主角有个隐藏技能"))
check("A route revise ending stays discussion",
      !AssistantFlow.isToolRequest("把结尾改成反转，方案再出一版"))
check("A route run this group",
      AssistantFlow.isToolRequest("运行这个分组"))
check("A route new project",
      AssistantFlow.isToolRequest("新建项目叫最后一瓶水"))
check("A route use named skill",
      AssistantFlow.isToolRequest("用电影感技能出方案"))
check("A route cases still discussion", CaseCatalog.builtin.allSatisfy {
    !AssistantFlow.isToolRequest($0.idea)
})

// A3. Conversation attachments capped at 8, newest wins.
let cappedA = AssistantFlow.cappedConversationAttachments(
    existing: (1...8).map { "f\($0).jpg" }, adding: ["f9.jpg", "f9.jpg"])
check("A conversation attachments capped",
      cappedA.count == 8 && cappedA.first == "f2.jpg"
          && cappedA.last == "f9.jpg")

// A4. Gated set includes audio + destructive rough cut.
check("A gated audio and rough cut",
      AgentTools.isGated("generate_audio")
          && AgentTools.isGated("timeline_rough_cut")
          && AgentTools.allNames.contains("generate_audio"))

// A5. create_node restrictions + duplicate titles.
var wsA = AgentWorkspace(projects: [], currentProjectID: nil)
_ = wsA.execute(toolCall("create_project",
    #"{"name":"A片","aspect_ratio":"16:9"}"#))
check("A create_project ratio", wsA.projects[0].aspectRatio == "16:9"
      && wsA.projects[0].timeline.aspectRatio == "16:9")
check("A create_node subject rejected",
      !wsA.execute(toolCall("create_node",
          #"{"kind":"subject","title":"少年","prompt":"x"}"#)).ok)
check("A create_node storyboard rejected",
      !wsA.execute(toolCall("create_node",
          #"{"kind":"storyboard","title":"分镜","prompt":"x"}"#)).ok)
_ = wsA.execute(toolCall("create_node",
    #"{"kind":"image","title":"镜头1 首帧","prompt":"废墟"}"#))
check("A create_node duplicate title rejected",
      !wsA.execute(toolCall("create_node",
          #"{"kind":"image","title":"镜头1 首帧","prompt":"别的"}"#)).ok)
_ = wsA.execute(toolCall("create_node",
    #"{"kind":"video","title":"镜头1 视频","prompt":"推近"}"#))
_ = wsA.execute(toolCall("create_node",
    #"{"kind":"audio","title":"配音1","prompt":"给你"}"#))
check("A rename to duplicate rejected",
      !wsA.execute(toolCall("update_node",
          #"{"node":"镜头1 视频","title":"镜头1 首帧"}"#)).ok)

// A6. Connect cycle rejected.
_ = wsA.execute(toolCall("connect_nodes",
    #"{"from":"镜头1 首帧","to":"镜头1 视频"}"#))
check("A connect cycle rejected",
      !wsA.execute(toolCall("connect_nodes",
          #"{"from":"镜头1 视频","to":"镜头1 首帧"}"#)).ok)

// A7. generate_audio queues an audio node, rejects image node.
let genAudioA = wsA.execute(toolCall("generate_audio",
    #"{"node":"配音1"}"#))
check("A generate_audio ok", genAudioA.ok
      && genAudioA.generationNodeID != nil)
check("A generate_audio wrong kind fails",
      !wsA.execute(toolCall("generate_audio",
          #"{"node":"镜头1 首帧"}"#)).ok)

// A8. batch_generate never regenerates done nodes.
if let idx = wsA.projects[0].nodes.firstIndex(
    where: { $0.title == "镜头1 首帧" }) {
    wsA.projects[0].nodes[idx].status = .done
}
let batchA = wsA.execute(toolCall("batch_generate", #"{"kind":"all"}"#))
check("A batch skips done", batchA.ok
      && batchA.contentForModel.contains("\"skipped_done\":1")
      && !batchA.batchNodeIDs.contains(
          wsA.projects[0].nodes.first { $0.title == "镜头1 首帧" }!.id))

// A9. quote excludes done/in-flight, lists audio as unpriced.
var wsQA = AgentWorkspace(projects: [], currentProjectID: nil)
_ = wsQA.execute(toolCall("create_project", #"{"name":"报价片"}"#))
_ = wsQA.execute(toolCall("create_node",
    #"{"kind":"image","title":"图1","prompt":"a"}"#))
_ = wsQA.execute(toolCall("create_node",
    #"{"kind":"audio","title":"配音","prompt":"台词"}"#))
let quoteA = wsQA.execute(toolCall("quote_estimate", "{}"))
check("A quote audio unpriced listed", quoteA.ok
      && quoteA.summary.contains("配音 1 条")
      && quoteA.summary.contains("未设单价")
      && quoteA.contentForModel.contains("\"audios\":1"))

// A10. plan_update >12 rejected (desktop plan.mjs parity).
let manyStepsA = (1...13).map { "\"步骤\($0)\"" }.joined(separator: ",")
check("A plan over 12 rejected",
      !wsA.execute(toolCall("plan_update",
          "{\"steps\":[\(manyStepsA)]}")).ok)

// A11. inspect_canvas surfaces error + truncation + counts.
if let idx = wsA.projects[0].nodes.firstIndex(
    where: { $0.title == "镜头1 视频" }) {
    wsA.projects[0].nodes[idx].status = .failed
    wsA.projects[0].nodes[idx].errorMessage = "上游超时"
    wsA.projects[0].nodes[idx].prompt = String(repeating: "长", count: 200)
}
let inspectA = wsA.execute(toolCall("inspect_canvas", "{}"))
check("A inspect error and truncation", inspectA.ok
      && inspectA.contentForModel.contains("上游超时")
      && inspectA.contentForModel.contains("\"prompt_truncated\":true")
      && inspectA.contentForModel.contains("composer_aspect_ratio"))

// A12. delete subject node removes its card; rename syncs card.
_ = wsA.execute(toolCall("create_subject",
    #"{"name":"少年","kind":"角色","desc":"瘦高"}"#))
_ = wsA.execute(toolCall("update_node",
    #"{"node":"少年","title":"少年阿水","prompt":"瘦高，蓝外套"}"#))
check("A subject rename syncs card",
      wsA.projects[0].subjects.first?.name == "少年阿水"
          && wsA.projects[0].subjects.first?.desc == "瘦高，蓝外套")
_ = wsA.execute(toolCall("delete_node", #"{"node":"少年阿水"}"#))
check("A delete subject removes card",
      wsA.projects[0].subjects.isEmpty)

// A13. add_to_timeline: duplicate clip allowed (editing), count
// reported truthfully; no-source node warns.
let addA = wsA.execute(toolCall("add_to_timeline",
    #"{"node":"镜头1 视频"}"#))
check("A add_to_timeline no-source warns", addA.ok
      && addA.summary.contains("还没生成素材")
      && addA.contentForModel.contains("\"has_source\":false"))

// A14. update_shot prompt edit resets done status.
_ = wsA.execute(toolCall("create_storyboard",
    #"{"title":"分镜表A","shots":[{"visual":"找水","image_prompt":"废墟","video_prompt":"推近","duration":6}]}"#))
if let ni = wsA.projects[0].nodes.firstIndex(
    where: { $0.title == "分镜表A" }) {
    wsA.projects[0].nodes[ni].shots[0].status = "done"
}
_ = wsA.execute(toolCall("update_shot",
    #"{"node":"分镜表A","shot_no":1,"image_prompt":"新首帧"}"#))
check("A update_shot resets done",
      wsA.projects[0].nodes.first { $0.title == "分镜表A" }?
          .shots.first?.status == "idle")

// A15. apply_workflow: builtin ratio follows composer, group unique.
var wsWA = AgentWorkspace(projects: [], currentProjectID: nil,
                          defaultAspect: "16:9")
_ = wsWA.execute(toolCall("create_project", #"{"name":"工作流片"}"#))
_ = wsWA.execute(toolCall("apply_workflow",
    #"{"workflow":"首帧→视频标准链"}"#))
_ = wsWA.execute(toolCall("apply_workflow",
    #"{"workflow":"首帧→视频标准链"}"#))
let groupsA = wsWA.projects[0].nodes.filter { $0.kind == .group }
check("A apply_workflow group titles unique",
      groupsA.count == 2
          && Set(groupsA.map { $0.title }).count == 2)
check("A apply_workflow builtin ratio",
      wsWA.projects[0].nodes
          .filter { $0.kind == .image || $0.kind == .video }
          .allSatisfy { $0.aspectRatio == "16:9" })

// A16. run_workflow empty-prompt excluded + cycle detection.
check("A hasCycle", {
    let a = CanvasNode(kind: .image, title: "a", prompt: "x", x: 0, y: 0)
    let b = CanvasNode(kind: .video, title: "b", prompt: "y", x: 0, y: 0)
    return SkillStore.hasCycle(nodes: [a, b], connections: [
        Connection(from: a.id, to: b.id),
        Connection(from: b.id, to: a.id)])
        && !SkillStore.hasCycle(nodes: [a, b], connections: [
            Connection(from: a.id, to: b.id)])
}())
check("A uniqueTitle",
      SkillStore.uniqueTitle("组", existing: ["组", "组 2"]) == "组 3"
          && SkillStore.uniqueTitle("新组", existing: ["组"]) == "新组")

// A17. Skill find prefers custom copy; effective workflow count.
let customCopyA = SkillDef(id: "my-cinematic", name: "电影感",
                           category: "自定义", desc: "我的版本",
                           systemPrompt: "按我的方法", builtin: false)
check("A find prefers custom",
      SkillStore.find("电影感",
                      in: SkillCatalog.builtin + [customCopyA])?.id
          == "my-cinematic")
check("A effectiveNodeCount", {
    let wf = WorkflowTemplate(id: "t", name: "t", desc: "", category: "c",
        nodes: [TemplateNode(key: "g", kind: .group, title: "组"),
                TemplateNode(key: "a", kind: .image, title: "图"),
                TemplateNode(key: "a", kind: .image, title: "图2")])
    return wf.effectiveNodeCount == 1
}())

// A18. Case suggested aspect.
check("A case aspect", CaseCatalog.builtin.allSatisfy {
    $0.suggestedAspect != nil
} && CaseCatalog.builtin.first { $0.id == "case-campus-band" }?
    .suggestedAspect == "16:9")

// A19. SKILL.md single-quote frontmatter + desktop caps.
let quotedA = SkillStore.parseSkillMD(
    "---\nname: '引号技能'\ndescription: '说明'\n---\n正文提示词")
check("A skillmd single quotes", quotedA?.name == "引号技能"
      && quotedA?.desc == "说明")
let longNameA = SkillStore.parseSkillMD(
    "---\nname: \(String(repeating: "名", count: 100))\n---\n正文")
check("A skillmd name capped", longNameA?.name.count == 80)

// ===== Parity audit domain B (merged 2.1.0) =====
// Domain B self-tests (canvas / nodes / storyboard / subjects / batch /
// groups). Paste into Tests/main.swift before the final summary; uses the
// existing check()/approx() helpers and only Core-subset types
// (CanvasMath, NodeExtras, Models) compiled by scripts/build-unsigned.sh.

// B1. Fit with real rects: a wide group frame is fully framed, and a
// layout too big for minScale anchors top-left instead of centering
// the overflow off both sides.
let groupRect = CGRect(x: 0, y: 0, width: 520, height: 420)
let fitGroup = CanvasMath.fitTransform(rects: [groupRect], viewport: viewport)
check("B fit group width inside",
      fitGroup.offset.width >= 0
      && fitGroup.offset.width + 520 * CGFloat(fitGroup.scale)
          <= viewport.width + 1)
let hugeRects = [CGRect(x: 0, y: 0, width: 210, height: 250),
                 CGRect(x: 20000, y: 20000, width: 210, height: 250)]
let fitHuge = CanvasMath.fitTransform(rects: hugeRects, viewport: viewport)
check("B fit huge anchors top-left visible",
      CanvasMath.anyRectVisible(rects: hugeRects, offset: fitHuge.offset,
                                scale: fitHuge.scale, viewport: viewport)
      && fitHuge.offset.width >= 0 && fitHuge.offset.height >= 0)

// B2. Zoom anchor: world point under an off-center anchor stays put;
// non-finite magnification/scale cannot poison the camera.
let zoomAnchor = CGPoint(x: 80, y: 120)
let zoomed = CanvasMath.zoomedCamera(
    startScale: 0.5, startOffset: CGSize(width: 10, height: 20),
    magnification: 2, viewport: viewport, anchor: zoomAnchor)
let worldBefore = CGPoint(x: (zoomAnchor.x - 10) / 0.5,
                          y: (zoomAnchor.y - 20) / 0.5)
let worldAfter = CGPoint(
    x: (zoomAnchor.x - zoomed.offset.width) / CGFloat(zoomed.scale),
    y: (zoomAnchor.y - zoomed.offset.height) / CGFloat(zoomed.scale))
check("B zoom anchor fixed",
      approx(Double(worldBefore.x), Double(worldAfter.x), 0.01)
      && approx(Double(worldBefore.y), Double(worldAfter.y), 0.01))
let zoomNaN = CanvasMath.zoomedCamera(
    startScale: .nan, startOffset: .zero, magnification: .infinity,
    viewport: viewport)
check("B zoom non-finite safe",
      zoomNaN.scale.isFinite && zoomNaN.offset.width.isFinite)

// B3. Free spawn: no overlap with existing rects, center kept when free.
let spawnExisting = [CGRect(x: 0, y: 0, width: 210, height: 250)]
let spawn = CanvasMath.freeSpawnPosition(
    center: CGPoint(x: 105, y: 125),
    size: CGSize(width: 210, height: 250), existing: spawnExisting)
let spawnRect = CGRect(x: spawn.x - 105, y: spawn.y - 125,
                       width: 210, height: 250)
check("B spawn avoids overlap", !spawnRect.intersects(spawnExisting[0]))
check("B spawn free center kept",
      CanvasMath.freeSpawnPosition(center: CGPoint(x: 900, y: 900),
                                   size: CGSize(width: 210, height: 250),
                                   existing: spawnExisting)
          == CGPoint(x: 900, y: 900))

// B4. @主体 longest-prefix match: "@少年走来" resolves to the 少年 card
// (Chinese has no word boundary), unknown refs are reported, and the
// injection carries the card version.
let boyCard = SubjectCard(name: "少年", kind: "角色", desc: "短发",
                          version: 3, locked: true)
let injectCJK = SubjectRef.inject(prompt: "@少年走来，抬头看天",
                                  subjects: [boyCard])
check("B inject CJK prefix match",
      injectCJK.prompt.contains("少年（角色·v3）：短发"))
check("B unresolved names reported",
      SubjectRef.unresolvedNames(in: "@少年 和 @路人甲",
                                 subjects: [boyCard]) == ["路人甲"])
check("B unique subject name",
      SubjectRef.uniqueName(base: "新主体",
                            existing: ["新主体", "新主体2"]) == "新主体3"
      && SubjectRef.uniqueName(base: "阿明", existing: ["新主体"]) == "阿明")

// B5. Batch summary: cancelled counts toward settled/total, duplicate
// ids are counted once, nextRunnable never returns a node twice.
let dupID = UUID()
let batchMixed = [
    BatchItem(id: dupID, status: "done"),
    BatchItem(id: dupID, status: "done"),
    BatchItem(id: UUID(), status: "failed"),
    BatchItem(id: UUID(), status: "cancelled"),
    BatchItem(id: UUID(), status: "queued"),
]
let summaryB = BatchLogic.summary(projectID: nil, items: batchMixed)
check("B batch counts add up",
      summaryB.total == 4 && summaryB.done == 1 && summaryB.failed == 1
      && summaryB.cancelled == 1 && summaryB.queued == 1
      && summaryB.settled == 3)
check("B batch nextRunnable deduped",
      BatchLogic.nextRunnable(
          items: [BatchItem(id: dupID, status: "queued"),
                  BatchItem(id: dupID, status: "queued")],
          runningCount: 0) == [dupID])

// B6. Shot per-kind status + generatability mirror prepareShotNode.
check("B shot kind status from node",
      ShotOps.kindStatus(linked: true, nodeStatus: "done",
                         legacy: "failed") == "done"
      && ShotOps.kindStatus(linked: false, nodeStatus: nil,
                            legacy: "done") == "idle")
check("B shot canGenerate fallback",
      ShotOps.canGenerate(Shot(visual: "街道"), kind: "image")
      && !ShotOps.canGenerate(Shot(), kind: "video"))

// B7. Group descendants are transitive (nested group members move too).
let outerG = UUID(), innerG = UUID(), memberA = UUID(), memberB = UUID()
let descendants = GroupLogic.descendantIDs(
    of: outerG,
    nodes: [(outerG, nil), (innerG, outerG),
            (memberA, innerG), (memberB, outerG), (UUID(), nil)])
check("B group descendants transitive",
      descendants == Set([innerG, memberA, memberB]))

// B8. Duplicate keeps group + result but not a running state; variant
// bumps the seed and carries no result.
var srcNode = CanvasNode(kind: .image, title: "首帧", prompt: "p",
                         x: 0, y: 0, status: .running, progress: 40,
                         resultURL: "https://example.com/a.png",
                         seed: 7)
srcNode.groupID = outerG
let dupNode = NodeOps.duplicate(srcNode)
check("B duplicate keeps group, idles running copy",
      dupNode.id != srcNode.id && dupNode.groupID == outerG
      && dupNode.status == .idle && dupNode.progress == 0
      && dupNode.resultURL == srcNode.resultURL)
let variantNode = NodeOps.variant(srcNode)
check("B variant seed+1 no result",
      variantNode.seed == 8 && variantNode.resultURL == nil
      && variantNode.status == .idle)

// ===== Parity audit domain C (merged 2.1.0) =====
// Domain C audit tests — merge into Tests/main.swift (uses its
// check/approx helpers). Only Channels.swift + MediaMath.swift +
// Models.swift types, matching the CI self-test compile list.

// Pricing honesty: a price row for a DIFFERENT model must not price
// the current model; a model-less per-kind row still may.
var mismatchChannel = ModelChannel(
    name: "错配渠道", baseURL: "https://example.com/v1",
    imageModel: "img-new", videoModel: "vid-1", audioModel: "tts-1")
mismatchChannel.prices = [
    ModelPrice(model: "img-old", kind: "image", unitPrice: 9),
]
let mismatch = Pricing.estimate(images: 1, videos: 0, avgSeconds: 6,
                                channel: mismatchChannel)
check("pricing other-model row not quoted",
      mismatch.amount == nil && mismatch.unknown.count == 1
      && mismatch.unknown[0].contains("img-new"))
mismatchChannel.prices = [
    ModelPrice(model: "", kind: "image", unitPrice: 2),
    ModelPrice(model: "tts-1", kind: "audio", unitPrice: 0.1,
               per: "second"),
]
let audioPriced = Pricing.estimate(images: 1, videos: 0, avgSeconds: 6,
                                   audioSeconds: 10,
                                   channel: mismatchChannel)
check("pricing model-less row + audio per-second",
      audioPriced.amount != nil
      && approx(audioPriced.amount!, 2 + 1.0)
      && audioPriced.unknown.isEmpty)
check("pricing audio node line priced",
      Pricing.nodeLine(kind: "audio", count: 1, seconds: 10,
                       channel: mismatchChannel).contains("¥1.00"))

// Poll classification: terminal spellings + progress shapes.
check("poll classify success/failure/pending",
      PollLogic.classify(status: "completed") == "success"
      && PollLogic.classify(status: "canceled") == "failure"
      && PollLogic.classify(status: "expired") == "failure"
      && PollLogic.classify(status: "processing") == "pending"
      && PollLogic.classify(status: "in_progress") == "pending"
      && PollLogic.classify(status: "") == "pending")
check("poll progress percent shapes",
      PollLogic.progressPercent(number: 40, text: nil) == 40
      && PollLogic.progressPercent(number: 0.4, text: nil) == 40
      && PollLogic.progressPercent(number: 1, text: nil) == 1
      && PollLogic.progressPercent(number: nil, text: "45%") == 45
      && PollLogic.progressPercent(number: nil, text: nil) == 0)
check("poll uncertain marker",
      PollLogic.isUncertain(
          errorMessage: "任务可能已提交并可能已计费")
      && !PollLogic.isUncertain(errorMessage: "生成失败")
      && !PollLogic.isUncertain(errorMessage: nil))

// Seed sanitize.
check("seed sanitize range",
      ParamCompat.sanitizeSeed(nil) == nil
      && ParamCompat.sanitizeSeed(-5) == 0
      && ParamCompat.sanitizeSeed(42) == 42
      && ParamCompat.sanitizeSeed(Int.max) == 2_147_483_000)

// Chat shaping: merge same-role, drop empty + leading assistant.
let shaped = ChatShaping.normalizeTurns([
    ["role": "assistant", "content": "旧回复"],
    ["role": "user", "content": "问题"],
    ["role": "user", "content": "【工具执行结果】ok"],
    ["role": "assistant", "content": "  "],
    ["role": "assistant", "content": "回答"],
])
check("chat shaping alternates from user",
      shaped.count == 2
      && shaped[0]["role"] == "user"
      && (shaped[0]["content"] ?? "").contains("工具执行结果")
      && shaped[1] == ["role": "assistant", "content": "回答"])
check("chat shaping empty history fallback",
      ChatShaping.normalizeTurns([]).first?["role"] == "user")

// Image mime sniffing.
check("image mime sniff",
      ImageMime.sniff(Data([0x89, 0x50, 0x4E, 0x47, 0, 0, 0, 0])).ext
          == "png"
      && ImageMime.sniff(Data([0xFF, 0xD8, 0xFF, 0xE0])).mime
          == "image/jpeg"
      && ImageMime.dataURL(Data([0x89, 0x50, 0x4E, 0x47]))
          .hasPrefix("data:image/png;base64,"))

// Model list dedupe.
check("model dedupe preserves order",
      ChannelLogic.dedupeModels(["a", " b ", "a", "", "c"])
          == ["a", "b", "c"])

// Panorama seam: 后 (yaw 180) wraps into two segments whose total
// width is a quarter of the equirect width, centred on the seam.
let panoSize = CGSize(width: 3600, height: 1800)
let backSegments = MediaMath.panoramaSegments(
    size: panoSize, yaw: 180, pitch: 0, fov: 90)
check("panorama back wraps seam",
      backSegments.count == 2
      && approx(Double(backSegments.reduce(0) { $0 + $1.width }), 900)
      && backSegments[0].maxX == 3600 && backSegments[1].minX == 0)
let frontSegments = MediaMath.panoramaSegments(
    size: panoSize, yaw: 0, pitch: 0, fov: 90)
check("panorama front single centred segment",
      frontSegments.count == 1
      && approx(Double(frontSegments[0].midX), 1800))
let directionSegments = MediaMath.panoramaDirectionSegments(size: panoSize)
check("panorama directions labelled + widths",
      directionSegments.map { $0.label } == ["前", "右", "后", "左"]
      && directionSegments.allSatisfy {
          approx(Double($0.segments.reduce(0) { $0 + $1.width }), 900)
      })

// Asset deletion: history / primary promotion / local orphan.
var assetNode = CanvasNode(kind: .image, title: "图", x: 0, y: 0,
                           status: .done, resultURL: "https://e/a.jpg",
                           resultURLs: ["https://e/b.jpg"],
                           historyURLs: ["https://e/old1.jpg",
                                         "https://e/old2.jpg"],
                           localResultFile: "local-1.jpg")
let delHistory = AssetLogic.deletingResult(from: assetNode,
                                           resultKey: "history-0")
check("asset delete history entry",
      delHistory.removed
      && delHistory.node.historyURLs == ["https://e/old2.jpg"]
      && delHistory.node.resultURL == "https://e/a.jpg")
let delPrimary = AssetLogic.deletingResult(from: assetNode,
                                           resultKey: "0")
check("asset delete primary promotes extra",
      delPrimary.removed
      && delPrimary.node.resultURL == "https://e/b.jpg"
      && delPrimary.node.resultURLs.isEmpty)
let delLocal = AssetLogic.deletingResult(from: assetNode,
                                         resultKey: "local")
check("asset delete local reports orphan file",
      delLocal.removed && delLocal.orphanFile == "local-1.jpg"
      && delLocal.node.localResultFile == nil)
let delMissing = AssetLogic.deletingResult(from: assetNode,
                                           resultKey: "history-9")
check("asset delete missing is no-op",
      !delMissing.removed && delMissing.node == assetNode)
var bareNode = CanvasNode(kind: .video, title: "片", x: 0, y: 0,
                          status: .done, resultURL: "https://e/v.mp4")
let delBare = AssetLogic.deletingResult(from: bareNode, resultKey: "0")
check("asset delete last result resets status",
      delBare.removed && delBare.node.status == .idle
      && delBare.node.resultURL == nil)
let refProject = Project(name: "p", nodes: [assetNode])
check("asset file still referenced check",
      AssetLogic.fileStillReferenced("local-1.jpg",
                                     projects: [refProject])
      && !AssetLogic.fileStillReferenced("nope.jpg",
                                         projects: [refProject]))

// ===== Parity audit domain D (merged 2.1.0) =====
// D snippets were written check(cond, "name"); adapt, don't rewrite.
func check(_ cond: Bool, _ name: String) { check(name, cond) }
// Domain D regression snippets — paste into the pure-logic self-test
// compile list from scripts/build-unsigned.sh (Models/Timeline/
// ProjectPackage/Director/Backend + check()). Not standalone.
// All names carry a d_ prefix to avoid colliding with Tests/main.swift.

// --- Timeline sanitize: huge/duplicate values fail soft ---
var d_doc = TimelineDoc.default
d_doc.tracks[0].clips = [
    TimelineClip(trackID: d_doc.tracks[0].id, title: "huge",
                 start: 1e12, duration: 1e12, trimStart: -5,
                 speed: 99, volume: 9, fadeIn: 100, fadeOut: 100),
    TimelineClip(trackID: d_doc.tracks[0].id, title: "dup",
                 start: 0, duration: 2),
]
d_doc.tracks[0].clips[1].id = d_doc.tracks[0].clips[0].id
let d_clean = TimelineOps.sanitized(d_doc)
check(d_clean.tracks[0].clips.allSatisfy {
    $0.start <= TimelineOps.maxTimelineSeconds
        && $0.duration <= TimelineOps.maxTimelineSeconds
        && $0.speed <= 4 && $0.volume <= 1.5
        && $0.fadeIn + $0.fadeOut <= $0.duration + 0.001
}, "D: sanitized caps start/duration/speed/volume/fades")
check(Set(d_clean.tracks[0].clips.map { $0.id }).count == 2,
      "D: sanitized reassigns duplicate clip ids")

// --- Duplicate ripple-inserts, never overlaps the next clip ---
var d_dup = TimelineDoc.default
let d_vid = d_dup.tracks[0].id
d_dup.tracks[0].clips = [
    TimelineClip(trackID: d_vid, title: "a", start: 0, duration: 2),
    TimelineClip(trackID: d_vid, title: "b", start: 2, duration: 2),
]
d_dup = TimelineOps.duplicateClip(
    d_dup, clipID: d_dup.tracks[0].clips[0].id).doc
check(d_dup.tracks[0].sortedClips.map { $0.start } == [0, 2, 4],
      "D: duplicate ripple-inserts and shifts later clips")
check(!TimelineOps.validate(d_dup).contains { $0.contains("重叠") },
      "D: duplicate leaves no overlap")

// --- Ripple delete floor: later clips never pulled into previous ---
var d_rip = TimelineDoc.default
let d_rid = d_rip.tracks[0].id
d_rip.tracks[0].clips = [
    TimelineClip(trackID: d_rid, title: "a", start: 0, duration: 10),
    TimelineClip(trackID: d_rid, title: "gap", start: 10, duration: 1),
    TimelineClip(trackID: d_rid, title: "b", start: 10.5, duration: 2),
]
d_rip = TimelineOps.rippleDelete(
    d_rip, clipID: d_rip.tracks[0].clips[1].id)
// Pulling b left by the deleted 1s would land it at 9.5, inside a;
// the floor holds it at a's end (10) instead.
check(d_rip.tracks[0].sortedClips.last?.start == 10,
      "D: ripple delete floor keeps clip out of previous")

// --- setSpeed clamps fades to new duration ---
var d_spd = TimelineDoc.default
d_spd.tracks[0].clips = [TimelineClip(
    trackID: d_spd.tracks[0].id, title: "s", start: 0, duration: 4,
    fadeIn: 2, fadeOut: 2)]
d_spd = TimelineOps.setSpeed(d_spd,
                             clipID: d_spd.tracks[0].clips[0].id,
                             speed: 4)
let d_spdClip = d_spd.tracks[0].clips[0]
check(d_spdClip.fadeIn + d_spdClip.fadeOut
        <= d_spdClip.duration + 0.001,
      "D: setSpeed clamps fades")

// --- Muted subtitle track: excluded everywhere, kind preserved ---
var d_mute = TimelineDoc.default
let d_subIdx = d_mute.tracks.firstIndex { $0.kind == .subtitle }!
d_mute.tracks[d_subIdx].muted = true
d_mute.tracks[d_subIdx].clips = [TimelineClip(
    trackID: d_mute.tracks[d_subIdx].id, title: "字幕", start: 0,
    duration: 2, text: "听不见")]
check(TimelineOps.subtitleClips(d_mute).isEmpty
        && TimelineOps.burnInClips(d_mute).isEmpty
        && TimelineOps.srtString(d_mute).isEmpty,
      "D: muted subtitle excluded from SRT/burn-in")
d_mute.tracks[d_subIdx].muted = false
check(TimelineOps.burnInClipsWithKind(d_mute).first?.kind == .subtitle,
      "D: burn-in kind comes from track, not title")

// --- SRT cue hygiene + overlap resolution ---
var d_srt = TimelineDoc.default
let d_sid = d_srt.tracks[d_subIdx].id
d_srt.tracks[d_subIdx].clips = [
    TimelineClip(trackID: d_sid, title: "1", start: 0, duration: 5,
                 text: "第一行\n\n第二行 --> 箭头"),
    TimelineClip(trackID: d_sid, title: "2", start: 2, duration: 2,
                 text: "重叠"),
]
let d_srtText = TimelineOps.srtString(d_srt)
check(d_srtText.contains("00:00:00,000 --> 00:00:02,000")
        && !d_srtText.contains("第二行 --> "),
      "D: SRT overlap trimmed, cue arrow escaped")

// --- VTT parse: header/NOTE/settings tolerated, bad time rejected ---
let d_vtt = """
WEBVTT

NOTE this is a comment

00:00:01.000 --> 00:00:03.000 align:start
你好

00:99:00.000 --> 00:99:02.000
坏时间
"""
let d_parsed = TimelineOps.parseSRT(d_vtt, trackID: d_sid)
check(d_parsed.count == 1 && d_parsed[0].text == "你好",
      "D: VTT parse skips NOTE/settings, rejects 99 minutes")

// --- FCPXML structure ---
var d_fc = TimelineDoc.default
d_fc.tracks[0].clips = [TimelineClip(
    trackID: d_fc.tracks[0].id, title: "v", start: 2, duration: 3,
    sourceFile: "clip.mov")]
d_fc.tracks[1].clips = [TimelineClip(
    trackID: d_fc.tracks[1].id, title: "a", start: 2.5, duration: 1,
    volume: 0.5, sourceFile: "voice.m4a")]
d_fc.tracks[d_subIdx].clips = [TimelineClip(
    trackID: d_fc.tracks[d_subIdx].id, title: "字幕", start: 2,
    duration: 2, text: "台词")]
let d_xml = TimelineOps.fcpxmlString(d_fc, projectName: "D")
check(d_xml.contains("<gap ") && d_xml.contains("lane=\"-")
        && d_xml.contains("media/clip.mov")
        && d_xml.contains("text-style-def")
        && d_xml.contains("adjust-volume")
        && !d_xml.contains("/Documents/refs/"),
      "D: FCPXML gap/connected audio/title/relative media")

// --- Rough cut keeps images alongside video, project aspect ---
var d_proj = Project(name: "D", aspectRatio: "16:9")
d_proj.nodes = [
    CanvasNode(kind: .video, title: "v", x: 0, y: 0),
    CanvasNode(kind: .image, title: "i", x: 300, y: 0),
]
d_proj.nodes[0].resultURL = "https://example.com/v.mp4"
d_proj.nodes[1].resultURL = "https://example.com/i.png"
let d_cut = TimelineFactory.roughCut(project: d_proj)
check(d_cut.aspectRatio == "16:9" && d_cut.clipCount == 2,
      "D: rough cut keeps video+image, uses project aspect")

// --- Exact 镜头N audio match (镜头1 must not match 镜头10) ---
var d_audioProj = Project(name: "D2")
var d_a10 = CanvasNode(kind: .audio, title: "镜头10 配音", x: 0, y: 0)
d_a10.audioFile = "a10.m4a"
d_audioProj.nodes = [d_a10]
check(TimelineFactory.audioNode(for: Shot(no: 1), in: d_audioProj) == nil
        && TimelineFactory.audioNode(for: Shot(no: 10), in: d_audioProj) != nil,
      "D: audioNode exact shot-number match")

// --- subtitlesFromDialogue: no dialogue keeps existing subtitles ---
var d_keep = TimelineDoc.default
d_keep.tracks[d_subIdx].clips = [TimelineClip(
    trackID: d_keep.tracks[d_subIdx].id, title: "旧", start: 0,
    duration: 2, text: "旧字幕")]
let d_noDialogue = TimelineFactory.subtitlesFromDialogue(
    project: Project(name: "空"), doc: d_keep)
check(TimelineOps.subtitleClips(d_noDialogue).count == 1,
      "D: no dialogue does not wipe subtitles")

// --- Project sanitize: dedupe + dangling refs dropped ---
var d_dirty = Project(name: "  ")
let d_n1 = CanvasNode(kind: .image, title: "n1", x: 0, y: 0)
var d_n2 = CanvasNode(kind: .image, title: "n2", x: 0, y: 0)
d_n2.id = d_n1.id
d_dirty.nodes = [d_n1, d_n2]
d_dirty.connections = [
    Connection(from: d_n1.id, to: UUID()),
    Connection(from: d_n1.id, to: d_n1.id),
]
let d_sane = d_dirty.sanitizedForPersistence()
check(d_sane.name == "未命名项目"
        && Set(d_sane.nodes.map { $0.id }).count == 2
        && d_sane.connections.isEmpty,
      "D: project sanitize dedupes, drops dangling/self links")

// --- Old JSON (no timeline field) still decodes ---
let d_oldJSON = #"{"id":"\#(UUID().uuidString)","name":"旧项目","nodes":[],"connections":[]}"#
let d_old = try? JSONDecoder().decode(
    Project.self, from: Data(d_oldJSON.utf8))
check(d_old != nil && d_old?.timeline.tracks.isEmpty == false,
      "D: legacy project JSON decodes with default timeline")

// --- Package validation ---
let d_future = Data(
    #"{"format":"beeftv-mobile-project","version":99,"project":{}}"#.utf8)
check((try? ProjectPackage.importProject(
        data: d_future,
        refsDir: URL(fileURLWithPath: "/tmp"))) == nil,
      "D: future package version rejected")
let d_noProject = Data(
    #"{"format":"beeftv-mobile-project","version":1}"#.utf8)
check((try? ProjectPackage.importProject(
        data: d_noProject,
        refsDir: URL(fileURLWithPath: "/tmp"))) == nil,
      "D: package without project rejected")

// --- Desktop timeline round-trip ---
var d_rt = Project(name: "往返")
var d_node = CanvasNode(kind: .video, title: "镜头1", x: 0, y: 0)
d_node.resultURL = "https://example.com/a.mp4"
d_rt.nodes = [d_node]
d_rt.timeline.tracks[0].clips = [TimelineClip(
    trackID: d_rt.timeline.tracks[0].id, nodeID: d_node.id,
    title: "镜头1", start: 1.5, duration: 3, speed: 1.5,
    sourceURL: "https://example.com/a.mp4",
    transition: "crossfade")]
let d_desktopData = try? ProjectPackage.exportDesktopJSON(project: d_rt)
let d_back = d_desktopData.flatMap {
    try? ProjectPackage.importProject(
        data: $0, refsDir: URL(fileURLWithPath: "/tmp"))
}
let d_backClip = d_back?.project.timeline.tracks
    .first { $0.kind == .video }?.clips.first
check(d_backClip?.start == 1.5 && d_backClip?.duration == 3
        && d_backClip?.transition == "crossfade"
        && d_backClip?.nodeID != nil,
      "D: desktop timeline export/import round-trip")

// --- Backend config / subtitle factory / sync dirty ---
check(BackendConfig(baseURL: "beeftv.example.com").isConfigured
        && !BackendConfig(baseURL: "ftp://x").isConfigured,
      "D: backend bare host ok, bad scheme not configured")
let d_emptyApply = SubtitleFactory.applying(
    segments: [], to: d_keep, offset: -10)
check(TimelineOps.subtitleClips(d_emptyApply).count == 1,
      "D: empty transcription keeps existing subtitles")
let d_stamp = Date()
check(SyncLogic.isDirty(
        updatedAt: d_stamp.addingTimeInterval(0.5),
        lastSyncedAt: d_stamp),
      "D: edit 0.5s after sync still counts dirty")

// --- Director tolerant decode / template / aspect prompt ---
let d_sceneJSON = Data(#"{"characters":[{"name":"甲"}],"props":[]}"#.utf8)
let d_scene = try? JSONDecoder().decode(
    DirectorScene.self, from: d_sceneJSON)
check(d_scene?.characters.count == 1,
      "D: director scene tolerates missing fields")
let d_templateKeep = DirectorOps.applyingTemplate(
    DirectorScene(), template: "不存在的模板")
check(d_templateKeep.props.count == DirectorScene().props.count,
      "D: invalid director template keeps scene")
let d_cam = DirectorCamera(name: "机位1")
check(DirectorExport.firstFramePrompt(
        scene: DirectorScene(), camera: d_cam, aspectRatio: "16:9")
        .contains("横版"),
      "D: first-frame prompt follows aspect")

// ===== Integration (2.1.0 shared-file fixes) =====

// I1. Old node JSON (no locked/gen* keys) decodes with defaults.
let iOldNodeJSON = #"{"kind":"image","title":"旧图","x":10,"y":20}"#
let iOldNode = try! JSONDecoder().decode(
    CanvasNode.self, from: Data(iOldNodeJSON.utf8))
check("I old node locked/gen defaults",
      !iOldNode.locked && iOldNode.genModel == nil
      && iOldNode.genChannel == nil && iOldNode.genTaskID == nil
      && iOldNode.genAt == nil && iOldNode.genSourceText == nil
      && !iOldNode.canResumeGeneration)

// I2. Locked + provenance round-trip; resume predicate; source text.
var iNode = CanvasNode(kind: .video, title: "镜头1 视频",
                       prompt: "推近", x: 0, y: 0, status: .running,
                       locked: true, genModel: "muse-video-2.0",
                       genChannel: "我的反代", genTaskID: "task-42",
                       genAt: Date(timeIntervalSince1970: 1_700_000_000))
let iEnc = JSONEncoder(); iEnc.dateEncodingStrategy = .iso8601
let iDec = JSONDecoder(); iDec.dateDecodingStrategy = .iso8601
let iBack = try! iDec.decode(CanvasNode.self,
                             from: try! iEnc.encode(iNode))
check("I locked/gen roundtrip",
      iBack.locked && iBack.genModel == "muse-video-2.0"
      && iBack.genChannel == "我的反代"
      && iBack.genTaskID == "task-42" && iBack.genAt != nil)
check("I canResume running+task", iBack.canResumeGeneration)
iNode.status = .done
check("I no resume when done", !iNode.canResumeGeneration)
iNode.status = .running; iNode.genTaskID = nil
check("I no resume without task", !iNode.canResumeGeneration)
check("I genSourceText real source",
      iBack.genSourceText?.contains("muse-video-2.0") == true
      && iBack.genSourceText?.contains("task-42") == true)

// I3. Duplicate unlocks + drops task; variant drops provenance.
let iDup = NodeOps.duplicate(iBack)
check("I duplicate unlocked no task",
      !iDup.locked && iDup.genTaskID == nil
      && iDup.genModel == "muse-video-2.0")
let iVar = NodeOps.variant(iBack)
check("I variant no provenance",
      !iVar.locked && iVar.genModel == nil
      && iVar.genChannel == nil && iVar.genTaskID == nil
      && iVar.genAt == nil)

// I4. Audio pricing: per-second row priced, missing row unpriced.
var iChannel = ModelChannel(name: "报价渠道", baseURL: "https://x/v1",
                            textModel: "t", imageModel: "img",
                            videoModel: "vid", audioModel: "tts")
iChannel.prices = [ModelPrice(model: "tts", kind: "audio",
                              unitPrice: 0.5, currency: "CNY",
                              per: "second")]
let iPriced = Pricing.estimate(images: 0, videos: 0, avgSeconds: 6,
                               audioSeconds: 20, channel: iChannel)
check("I audio per-second priced",
      iPriced.amount != nil && approx(iPriced.amount!, 10)
      && iPriced.unknown.isEmpty)
var iNoPrice = iChannel; iNoPrice.prices = []
let iUnpriced = Pricing.estimate(images: 0, videos: 0, avgSeconds: 6,
                                 audioSeconds: 20, channel: iNoPrice)
check("I audio unpriced listed not zero",
      iUnpriced.amount == nil
      && iUnpriced.unknown.contains { $0.contains("音频") })
check("I pricing summary carries audio",
      Pricing.summary(images: 0, videos: 0, avgSeconds: 6,
                      audioSeconds: 20, channel: iChannel)
          .contains("tts"))

// I5. Agent path: locked subject card blocks update_node sync and
// survives delete_node of its subject node.
var iCard = SubjectCard(name: "少年", kind: "角色", desc: "定稿设定",
                        version: 2, locked: true)
var iSubjectNode = CanvasNode(kind: .subject, title: "少年",
                              prompt: "定稿设定", x: 0, y: 0)
iSubjectNode.subjectID = iCard.id
var iProj = Project(name: "锁定片", nodes: [iSubjectNode],
                    subjects: [iCard])
var iWS = AgentWorkspace(projects: [iProj],
                         currentProjectID: iProj.id)
let iBlocked = iWS.execute(toolCall(
    "update_node", #"{"node":"少年","prompt":"改掉设定"}"#))
check("I agent locked subject update blocked",
      !iBlocked.ok
      && iWS.projects[0].subjects[0].desc == "定稿设定")
let iDeleted = iWS.execute(toolCall(
    "delete_node", #"{"node":"少年"}"#))
check("I agent delete keeps locked card",
      iDeleted.ok && iWS.projects[0].nodes.isEmpty
      && iWS.projects[0].subjects.count == 1
      && iWS.projects[0].subjects[0].locked)
_ = iCard; _ = iProj

if failures > 0 {
    print("SELF-TESTS FAILED: \(failures)")
    exit(1)
}
print("ALL SELF-TESTS PASSED")
