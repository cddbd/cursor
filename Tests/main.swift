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

if failures > 0 {
    print("SELF-TESTS FAILED: \(failures)")
    exit(1)
}
print("ALL SELF-TESTS PASSED")
