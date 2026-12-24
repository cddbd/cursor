import Foundation
import CoreGraphics

/// Pure canvas transform math, shared by the UI and the CI self-tests
/// (Tests/main.swift). No SwiftUI here on purpose: these functions are
/// compiled and exercised on the build runner before every IPA build.
enum CanvasMath {
    static let nodeW: Double = 210
    static let nodeH: Double = 250
    static let minScale: Double = 0.15
    static let maxScale: Double = 1.5

    static func clampScale(_ s: Double) -> Double {
        guard s.isFinite else { return 0.62 }
        return min(maxScale, max(minScale, s))
    }

    /// Node position during a drag. `start` is captured once when the drag
    /// begins; `translation` is in screen points (global coordinate space).
    /// Calling this repeatedly with growing translations is drift-free:
    /// the result depends only on start + total translation / scale.
    static func draggedPosition(start: CGPoint, translation: CGSize, scale: Double) -> CGPoint {
        let s = CGFloat(clampScale(scale))
        return CGPoint(x: start.x + translation.width / s,
                       y: start.y + translation.height / s)
    }

    /// Screen rect of a node under camera (offset, scale).
    static func nodeScreenRect(x: Double, y: Double, offset: CGSize, scale: Double) -> CGRect {
        CGRect(x: offset.width + CGFloat(x * scale),
               y: offset.height + CGFloat(y * scale),
               width: CGFloat(nodeW * scale),
               height: CGFloat(nodeH * scale))
    }

    static func anyNodeVisible(nodes: [(x: Double, y: Double)],
                               offset: CGSize, scale: Double, viewport: CGSize) -> Bool {
        anyRectVisible(rects: nodes.map {
            CGRect(x: $0.x, y: $0.y, width: nodeW, height: nodeH)
        }, offset: offset, scale: scale, viewport: viewport)
    }

    /// Visibility with real node sizes (a group frame is far bigger than
    /// a card; pretending every node is 210x250 both misses a visible
    /// group and counts a hidden collapsed member as on-screen).
    static func anyRectVisible(rects: [CGRect],
                               offset: CGSize, scale: Double, viewport: CGSize) -> Bool {
        let vp = CGRect(origin: .zero, size: viewport)
        let s = CGFloat(clampScale(scale))
        return rects.contains {
            CGRect(x: offset.width + $0.minX * s,
                   y: offset.height + $0.minY * s,
                   width: $0.width * s, height: $0.height * s).intersects(vp)
        }
    }

    /// Camera that frames all nodes inside the viewport (centered).
    static func fitTransform(nodes: [(x: Double, y: Double)],
                             viewport: CGSize) -> (scale: Double, offset: CGSize) {
        fitTransform(rects: nodes.map {
            CGRect(x: $0.x, y: $0.y, width: nodeW, height: nodeH)
        }, viewport: viewport)
    }

    /// Fit using each node's real size. When even minScale cannot fit
    /// everything, anchor the top-left inside the viewport instead of
    /// centering: centered overflow hides the first nodes on both sides,
    /// top-left at least shows where the layout starts.
    static func fitTransform(rects: [CGRect],
                             viewport: CGSize) -> (scale: Double, offset: CGSize) {
        guard !rects.isEmpty, viewport.width > 10, viewport.height > 10 else {
            return (0.62, CGSize(width: 20, height: 20))
        }
        let minX = rects.map { Double($0.minX) }.min() ?? 0
        let minY = rects.map { Double($0.minY) }.min() ?? 0
        let maxX = rects.map { Double($0.maxX) }.max() ?? 0
        let maxY = rects.map { Double($0.maxY) }.max() ?? 0
        let w = max(1, maxX - minX), h = max(1, maxY - minY)
        let s = clampScale(min(Double(viewport.width - 32) / w,
                               Double(viewport.height - 140) / h))
        let fitsW = w * s <= Double(viewport.width - 32) + 0.5
        let fitsH = h * s <= Double(viewport.height - 140) + 0.5
        let offset = CGSize(
            width: (fitsW ? (viewport.width - CGFloat(w * s)) / 2 : 16)
                - CGFloat(minX * s),
            height: (fitsH ? max(16, (viewport.height - CGFloat(h * s)) / 2) : 16)
                - CGFloat(minY * s))
        return (s, offset)
    }

    /// Camera for freshly built storyboard rows: scale by width so each row
    /// is readable, top-aligned; user pans down for later rows.
    static func focusTransform(nodes: [(x: Double, y: Double)],
                               viewport: CGSize) -> (scale: Double, offset: CGSize) {
        focusTransform(rects: nodes.map {
            CGRect(x: $0.x, y: $0.y, width: nodeW, height: nodeH)
        }, viewport: viewport)
    }

    static func focusTransform(rects: [CGRect],
                               viewport: CGSize) -> (scale: Double, offset: CGSize) {
        guard !rects.isEmpty, viewport.width > 10 else {
            return (0.62, CGSize(width: 20, height: 20))
        }
        let minX = rects.map { Double($0.minX) }.min() ?? 0
        let minY = rects.map { Double($0.minY) }.min() ?? 0
        let maxX = rects.map { Double($0.maxX) }.max() ?? 0
        let w = max(1, maxX - minX)
        // A single node should end up readable, not shrunk to fit a
        // whole storyboard width; a wide row still scales by width.
        let s = min(1.0, max(0.3, Double(viewport.width - 32) / w))
        return (s, CGSize(width: 16 - CGFloat(minX * s),
                          height: 24 - CGFloat(minY * s)))
    }

    /// Zoom keeping an anchor point fixed on screen: the world point
    /// under `anchor` (screen points) stays under it. The pinch UI on
    /// iOS 16 has no centroid, so it passes the viewport center; the
    /// math itself is anchor-correct for any anchor.
    static func zoomedCamera(startScale: Double, startOffset: CGSize,
                             magnification: Double, viewport: CGSize,
                             anchor: CGPoint? = nil)
        -> (scale: Double, offset: CGSize) {
        let base = startScale.isFinite && startScale > 0 ? startScale : 0.62
        let mag = magnification.isFinite && magnification > 0 ? magnification : 1
        let newScale = clampScale(base * mag)
        let ratio = CGFloat(newScale / base)
        let a = anchor ?? CGPoint(x: viewport.width / 2, y: viewport.height / 2)
        let offset = CGSize(width: a.x - (a.x - startOffset.width) * ratio,
                            height: a.y - (a.y - startOffset.height) * ratio)
        return (newScale, offset)
    }

    /// First spawn position near `center` whose rect does not overlap
    /// any existing rect (with a small gap). Scans a widening ring of
    /// grid offsets; falls back to the center itself after the scan so
    /// spawning never fails. Replaces count-based cascading, which
    /// re-used the same spot after deletions and stacked new nodes
    /// exactly on top of old ones.
    static func freeSpawnPosition(center: CGPoint, size: CGSize,
                                  existing: [CGRect]) -> CGPoint {
        func rect(at p: CGPoint) -> CGRect {
            CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2,
                   width: size.width, height: size.height)
        }
        func isFree(_ p: CGPoint) -> Bool {
            let r = rect(at: p).insetBy(dx: -12, dy: -12)
            return !existing.contains { $0.intersects(r) }
        }
        if isFree(center) { return center }
        let stepX = size.width + 36, stepY = size.height + 36
        for ring in 1...6 {
            for dx in -ring...ring {
                for dy in -ring...ring where max(abs(dx), abs(dy)) == ring {
                    let p = CGPoint(x: center.x + CGFloat(dx) * stepX,
                                    y: center.y + CGFloat(dy) * stepY)
                    if isFree(p) { return p }
                }
            }
        }
        return center
    }

    /// Storyboard layout: one row per scene, image left / video right.
    static func storyboardPositions(sceneCount: Int)
        -> [(image: CGPoint, video: CGPoint)] {
        (0..<max(0, sceneCount)).map { i in
            let y = 60 + Double(i) * 300
            return (CGPoint(x: 40, y: y), CGPoint(x: 300, y: y))
        }
    }

    /// Repair a persisted coordinate that would render off-screen forever.
    static func sanitized(_ value: Double, fallback: Double) -> Double {
        (value.isFinite && abs(value) <= 100000) ? value : fallback
    }
}

/// Pure storyboard JSON parsing, shared by AppStore and CI self-tests.
enum StoryboardParser {
    struct Scene {
        var title: String
        var imagePrompt: String
        var videoPrompt: String
        var duration: Int
    }
    static func parse(_ text: String) -> (title: String, scenes: [Scene])? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"),
              let data = String(text[start...end]).data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let raw = obj["scenes"] as? [[String: Any]], !raw.isEmpty else { return nil }
        let scenes = raw.enumerated().map { i, scene in
            Scene(title: (scene["title"] as? String) ?? "镜头\(i + 1)",
                  imagePrompt: (scene["image_prompt"] as? String) ?? "",
                  videoPrompt: (scene["video_prompt"] as? String) ?? "",
                  duration: max(4, min(15, (scene["duration"] as? NSNumber)?.intValue ?? 6)))
        }
        let title = ((obj["title"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (title, scenes)
    }
}
