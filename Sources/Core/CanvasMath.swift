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
        let vp = CGRect(origin: .zero, size: viewport)
        return nodes.contains {
            nodeScreenRect(x: $0.x, y: $0.y, offset: offset, scale: scale).intersects(vp)
        }
    }

    /// Camera that frames all nodes inside the viewport (centered).
    static func fitTransform(nodes: [(x: Double, y: Double)],
                             viewport: CGSize) -> (scale: Double, offset: CGSize) {
        guard !nodes.isEmpty, viewport.width > 10, viewport.height > 10 else {
            return (0.62, CGSize(width: 20, height: 20))
        }
        let minX = nodes.map { $0.x }.min() ?? 0
        let minY = nodes.map { $0.y }.min() ?? 0
        let maxX = (nodes.map { $0.x }.max() ?? 0) + nodeW
        let maxY = (nodes.map { $0.y }.max() ?? 0) + nodeH
        let w = max(1, maxX - minX), h = max(1, maxY - minY)
        let s = clampScale(min(Double(viewport.width - 32) / w,
                               Double(viewport.height - 140) / h))
        let offset = CGSize(
            width: (viewport.width - CGFloat(w * s)) / 2 - CGFloat(minX * s),
            height: max(16, (viewport.height - CGFloat(h * s)) / 2) - CGFloat(minY * s))
        return (s, offset)
    }

    /// Camera for freshly built storyboard rows: scale by width so each row
    /// is readable, top-aligned; user pans down for later rows.
    static func focusTransform(nodes: [(x: Double, y: Double)],
                               viewport: CGSize) -> (scale: Double, offset: CGSize) {
        guard !nodes.isEmpty, viewport.width > 10 else {
            return (0.62, CGSize(width: 20, height: 20))
        }
        let minX = nodes.map { $0.x }.min() ?? 0
        let minY = nodes.map { $0.y }.min() ?? 0
        let maxX = (nodes.map { $0.x }.max() ?? 0) + nodeW
        let w = max(1, maxX - minX)
        let s = min(1.0, max(0.3, Double(viewport.width - 32) / w))
        return (s, CGSize(width: 16 - CGFloat(minX * s),
                          height: 24 - CGFloat(minY * s)))
    }

    /// Zoom keeping the viewport center anchored (content under the center
    /// stays under the center, so pinch doesn't fling nodes away).
    static func zoomedCamera(startScale: Double, startOffset: CGSize,
                             magnification: Double, viewport: CGSize)
        -> (scale: Double, offset: CGSize) {
        let newScale = clampScale(startScale * magnification)
        let ratio = CGFloat(newScale / startScale)
        let cx = viewport.width / 2, cy = viewport.height / 2
        let offset = CGSize(width: cx - (cx - startOffset.width) * ratio,
                            height: cy - (cy - startOffset.height) * ratio)
        return (newScale, offset)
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
