import Foundation
import UIKit
import AVFoundation
import CoreImage
import Vision

/// Phase 5 pixel/AV work behind the media tools. Not in the CI
/// self-test compile list (UIKit/AVFoundation); the geometry it
/// relies on is pure and tested in MediaMath.swift.
///
/// Honest limits (iOS 16 target):
///  - 智能抠图 (VNGenerateForegroundInstanceMaskRequest) runs on
///    iOS 17+; on iOS 16 the UI says so and offers 纯色背景去除
///    (corner-color keying below) instead of faking it.
///  - 去字幕 / 超分 / 拆镜 need the Phase 7 backend; no local fake.

extension CanvasNode {
    /// What to display/play for this node's result: a local
    /// media-tool file wins over the remote generation URL.
    func resultDisplayURL(refsDir: URL) -> URL? {
        if let localResultFile {
            return refsDir.appendingPathComponent(localResultFile)
        }
        if let resultURL, !resultURL.isEmpty {
            return URL(string: resultURL)
        }
        return nil
    }
}

enum MediaProcessing {
    private static let ciContext = CIContext(options: nil)

    // MARK: Loading

    /// Node result image: local tool output first, then remote
    /// result, then the uploaded reference image.
    static func loadNodeImage(_ node: CanvasNode,
                              refsDir: URL) async -> UIImage? {
        if let file = node.localResultFile,
           let image = UIImage(contentsOfFile:
               refsDir.appendingPathComponent(file).path) {
            return normalized(image)
        }
        if let urlString = node.resultURL,
           let image = await loadImage(urlString: urlString) {
            return image
        }
        if let file = node.referenceFile,
           let image = UIImage(contentsOfFile:
               refsDir.appendingPathComponent(file).path) {
            return normalized(image)
        }
        return nil
    }

    static func loadImage(urlString: String) async -> UIImage? {
        guard let url = URL(string: urlString) else { return nil }
        if url.isFileURL {
            guard let image = UIImage(contentsOfFile: url.path)
            else { return nil }
            return normalized(image)
        }
        // Expired result URLs return an error page with HTTP 4xx;
        // never hand that to UIImage and call it a load failure
        // indistinguishable from a network drop.
        guard let (data, resp) = try? await URLSession.shared.data(from: url),
              (200..<300).contains(
                (resp as? HTTPURLResponse)?.statusCode ?? 0),
              let image = UIImage(data: data) else { return nil }
        return normalized(image)
    }

    /// Redraw so imageOrientation is .up and size == pixel size at
    /// scale 1; every tool below assumes that.
    static func normalized(_ image: UIImage) -> UIImage {
        if image.imageOrientation == .up && image.scale == 1 {
            return image
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let size = CGSize(width: image.size.width * image.scale,
                          height: image.size.height * image.scale)
        return UIGraphicsImageRenderer(size: size, format: format)
            .image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }

    // MARK: Saving into refs

    @discardableResult
    static func saveImage(_ image: UIImage, refsDir: URL,
                          prefix: String, png: Bool = false) -> String? {
        guard let data = png ? image.pngData()
            : image.jpegData(compressionQuality: 0.92) else { return nil }
        return saveData(data, refsDir: refsDir, prefix: prefix,
                        ext: png ? "png" : "jpg")
    }

    @discardableResult
    static func saveData(_ data: Data, refsDir: URL, prefix: String,
                         ext: String) -> String? {
        let name = "\(prefix)-\(UUID().uuidString.prefix(8)).\(ext)"
        do {
            try data.write(to: refsDir.appendingPathComponent(name),
                           options: [.atomic])
            return name
        } catch {
            return nil
        }
    }

    // MARK: Image ops (rects are in image points == pixels, scale 1)

    static func crop(_ image: UIImage, rect: CGRect) -> UIImage? {
        let bounds = CGRect(origin: .zero, size: image.size)
        let clipped = rect.intersection(bounds).integral
        guard clipped.width >= 1, clipped.height >= 1,
              let cg = image.cgImage?.cropping(to: clipped)
        else { return nil }
        return UIImage(cgImage: cg)
    }

    static func gridSplit(_ image: UIImage, cols: Int, rows: Int)
        -> [UIImage] {
        MediaMath.gridSplitRects(cols: cols, rows: rows, size: image.size)
            .compactMap { crop(image, rect: $0) }
    }

    /// Crop 1-2 panorama segments and stitch horizontally, so a
    /// window crossing the ±180 seam （后） is centred correctly.
    static func cropSegments(_ image: UIImage,
                             segments: [CGRect]) -> UIImage? {
        let parts = segments.compactMap { crop(image, rect: $0) }
        guard let first = parts.first else { return nil }
        if parts.count == 1 { return first }
        let size = CGSize(
            width: parts.reduce(0) { $0 + $1.size.width },
            height: first.size.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format)
            .image { _ in
                var x: CGFloat = 0
                for part in parts {
                    part.draw(in: CGRect(x: x, y: 0,
                                         width: part.size.width,
                                         height: size.height))
                    x += part.size.width
                }
            }
    }

    static func applyColor(_ image: UIImage,
                           params: ColorAdjustParams) -> UIImage? {
        let p = params.clamped()
        guard let input = CIImage(image: image) else { return nil }
        var output = input
        if let filter = CIFilter(name: "CIColorControls") {
            filter.setValue(output, forKey: kCIInputImageKey)
            filter.setValue(p.brightness, forKey: kCIInputBrightnessKey)
            filter.setValue(p.contrast, forKey: kCIInputContrastKey)
            filter.setValue(p.saturation, forKey: kCIInputSaturationKey)
            if let result = filter.outputImage { output = result }
        }
        if p.temperature != 0,
           let filter = CIFilter(name: "CITemperatureAndTint") {
            filter.setValue(output, forKey: kCIInputImageKey)
            filter.setValue(CIVector(x: 6500, y: 0),
                            forKey: "inputNeutral")
            filter.setValue(CIVector(x: CGFloat(p.temperatureKelvin),
                                     y: 0),
                            forKey: "inputTargetNeutral")
            if let result = filter.outputImage { output = result }
        }
        guard let cg = ciContext.createCGImage(output,
                                               from: output.extent)
        else { return nil }
        return UIImage(cgImage: cg)
    }

    /// Flatten a PencilKit drawing (transparent PNG) over the base.
    static func flatten(base: UIImage, overlay: UIImage) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: base.size, format: format)
            .image { _ in
                base.draw(in: CGRect(origin: .zero, size: base.size))
                overlay.draw(in: CGRect(origin: .zero, size: base.size))
            }
    }

    static func transform(_ image: UIImage,
                          op: ImageTransformOp) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        switch op {
        case .flipHorizontal, .flipVertical:
            return UIGraphicsImageRenderer(size: image.size,
                                           format: format).image { ctx in
                let cg = ctx.cgContext
                if op == .flipHorizontal {
                    cg.translateBy(x: image.size.width, y: 0)
                    cg.scaleBy(x: -1, y: 1)
                } else {
                    cg.translateBy(x: 0, y: image.size.height)
                    cg.scaleBy(x: 1, y: -1)
                }
                image.draw(in: CGRect(origin: .zero, size: image.size))
            }
        case .rotateLeft, .rotateRight:
            let size = CGSize(width: image.size.height,
                              height: image.size.width)
            return UIGraphicsImageRenderer(size: size,
                                           format: format).image { ctx in
                let cg = ctx.cgContext
                cg.translateBy(x: size.width / 2, y: size.height / 2)
                cg.rotate(by: op == .rotateRight
                          ? CGFloat.pi / 2 : -CGFloat.pi / 2)
                image.draw(in: CGRect(
                    x: -image.size.width / 2,
                    y: -image.size.height / 2,
                    width: image.size.width,
                    height: image.size.height))
            }
        }
    }

    /// 纯色背景去除: key out pixels close to the corner color.
    /// tolerance 0...1; alpha feathers across a soft band so edges
    /// are not razor-cut. Works on near-solid backgrounds only —
    /// the UI says exactly that.
    static func removeSolidBackground(_ image: UIImage,
                                      tolerance: Double) -> UIImage? {
        let capped = downscaled(image, maxSide: 1280)
        guard let cg = capped.cgImage else { return nil }
        let width = cg.width, height = cg.height
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let ctx = CGContext(
            data: &pixels, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        // Corner color = average of the four corners.
        var key = (r: 0.0, g: 0.0, b: 0.0)
        let corners = [0, (width - 1) * 4,
                       (height - 1) * width * 4,
                       ((height - 1) * width + width - 1) * 4]
        for offset in corners {
            key.r += Double(pixels[offset]) / 4
            key.g += Double(pixels[offset + 1]) / 4
            key.b += Double(pixels[offset + 2]) / 4
        }
        let tol = min(1, max(0, tolerance))
        let inner = tol * 0.55          // fully transparent inside
        let outer = inner + 0.18        // feather band
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let dr = Double(pixels[i]) - key.r
            let dg = Double(pixels[i + 1]) - key.g
            let db = Double(pixels[i + 2]) - key.b
            let distance = (dr * dr + dg * dg + db * db).squareRoot()
                / 441.7                  // max RGB distance
            let alpha: Double
            if distance <= inner { alpha = 0 }
            else if distance >= outer { alpha = 1 }
            else { alpha = (distance - inner) / (outer - inner) }
            // Premultiplied storage: scale RGB with the new alpha.
            let oldAlpha = Double(pixels[i + 3]) / 255
            let scale = oldAlpha > 0 ? alpha / oldAlpha : 0
            pixels[i] = UInt8(min(255, Double(pixels[i]) * scale))
            pixels[i + 1] = UInt8(min(255, Double(pixels[i + 1]) * scale))
            pixels[i + 2] = UInt8(min(255, Double(pixels[i + 2]) * scale))
            pixels[i + 3] = UInt8(alpha * 255)
        }
        guard let out = ctx.makeImage() else { return nil }
        return UIImage(cgImage: out)
    }

    /// PencilKit mask painting -> OpenAI-style mask PNG data:
    /// painted area becomes transparent (repaint), the rest stays
    /// opaque white. Sized to the source image.
    static func maskPNG(drawing: UIImage, size: CGSize) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let painted = UIGraphicsImageRenderer(size: size, format: format)
            .image { _ in
                drawing.draw(in: CGRect(origin: .zero, size: size))
            }
        guard let cg = painted.cgImage else { return nil }
        let width = cg.width, height = cg.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let ctx = CGContext(
            data: &pixels, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let paintedAlpha = pixels[i + 3]
            pixels[i] = 255
            pixels[i + 1] = 255
            pixels[i + 2] = 255
            pixels[i + 3] = 255 - paintedAlpha
        }
        guard let out = ctx.makeImage() else { return nil }
        return UIImage(cgImage: out).pngData()
    }

    static var smartCutoutAvailable: Bool {
        if #available(iOS 17.0, *) { return true }
        return false
    }

    /// 智能抠图 via Vision foreground instance mask (iOS 17+).
    /// Returns transparent-background PNG-ready image, nil on
    /// iOS 16 or when Vision finds no foreground.
    static func smartCutout(_ image: UIImage) -> UIImage? {
        guard #available(iOS 17.0, *),
              let cg = image.cgImage else { return nil }
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do {
            try handler.perform([request])
            guard let observation = request.results?.first,
                  !observation.allInstances.isEmpty else { return nil }
            let buffer = try observation.generateScaledMaskForImage(
                forInstances: observation.allInstances, from: handler)
            let input = CIImage(cgImage: cg)
            let mask = CIImage(cvPixelBuffer: buffer)
            guard let filter = CIFilter(name: "CIBlendWithMask")
            else { return nil }
            filter.setValue(input, forKey: kCIInputImageKey)
            filter.setValue(
                CIImage(color: .clear).cropped(to: input.extent),
                forKey: kCIInputBackgroundImageKey)
            filter.setValue(mask, forKey: kCIInputMaskImageKey)
            guard let output = filter.outputImage,
                  let outCG = ciContext.createCGImage(
                    output, from: input.extent) else { return nil }
            return UIImage(cgImage: outCG)
        } catch {
            return nil
        }
    }

    static func downscaled(_ image: UIImage,
                           maxSide: CGFloat) -> UIImage {
        let longest = max(image.size.width, image.size.height)
        guard longest > maxSide, longest > 0 else { return image }
        let scale = maxSide / longest
        let size = CGSize(width: image.size.width * scale,
                          height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format)
            .image { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
    }

    // MARK: Video

    static func videoAsset(_ node: CanvasNode,
                           refsDir: URL) -> AVURLAsset? {
        guard let url = node.resultDisplayURL(refsDir: refsDir)
        else { return nil }
        return AVURLAsset(url: url)
    }

    struct VideoInfo {
        var duration: Double = 0
        var width: Int = 0
        var height: Int = 0
        var hasAudio: Bool = false
    }

    static func videoInfo(_ asset: AVURLAsset) async -> VideoInfo {
        var info = VideoInfo()
        if let duration = try? await asset.load(.duration) {
            info.duration = CMTimeGetSeconds(duration)
        }
        if let tracks = try? await asset.loadTracks(
            withMediaType: .video), let track = tracks.first {
            if let size = try? await track.load(.naturalSize),
               let transform = try? await track.load(.preferredTransform) {
                let applied = size.applying(transform)
                info.width = Int(abs(applied.width))
                info.height = Int(abs(applied.height))
            }
        }
        if let audio = try? await asset.loadTracks(withMediaType: .audio) {
            info.hasAudio = !audio.isEmpty
        }
        return info
    }

    /// 抽帧 / 封面: frame at `seconds` (clamped by the caller).
    static func extractFrame(asset: AVURLAsset,
                             at seconds: Double) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let tolerance = CMTime(seconds: 0.25, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let time = CMTime(seconds: max(0, seconds),
                          preferredTimescale: 600)
        return await withCheckedContinuation { continuation in
            generator.generateCGImagesAsynchronously(
                forTimes: [NSValue(time: time)]) { _, cgImage, _, result, _ in
                if result == .succeeded, let cgImage {
                    continuation.resume(returning: UIImage(cgImage: cgImage))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// 截取片段: re-encode [start, end] to an mp4 in refs.
    /// Returns the filename, or nil on export failure.
    static func trimVideo(asset: AVURLAsset, start: Double,
                          end: Double, refsDir: URL) async -> String? {
        guard end > start else { return nil }
        let name = "trim-\(UUID().uuidString.prefix(8)).mp4"
        let output = refsDir.appendingPathComponent(name)
        guard let session = AVAssetExportSession(
            asset: asset, presetName: AVAssetExportPresetHighestQuality)
        else { return nil }
        session.outputURL = output
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        session.timeRange = CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 600),
            end: CMTime(seconds: end, preferredTimescale: 600))
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously {
                continuation.resume()
            }
        }
        guard session.status == .completed else {
            try? FileManager.default.removeItem(at: output)
            return nil
        }
        return name
    }
}

// MARK: - AppStore glue for media-tool outputs

extension AppStore {
    /// Replace a node's result with a local media-tool file. The
    /// outgoing remote result is kept in 生成历史.
    func replaceNodeResult(projectID: UUID, nodeID: UUID, file: String) {
        updateNode(projectID: projectID, nodeID: nodeID) {
            $0.historyURLs = HistoryLogic.appending(
                previous: $0.resultURL, to: $0.historyURLs)
            $0.localResultFile = file
            $0.status = .done
            $0.progress = 100
            $0.errorMessage = nil
        }
    }

    /// Create a media node from a local file next to `near` (or at
    /// a cascade position), optionally connected from it.
    @discardableResult
    func addMediaNode(projectID: UUID, kind: NodeKind, title: String,
                      prompt: String, file: String,
                      near: CanvasNode?, connectFrom: UUID? = nil,
                      offsetIndex: Int = 0) -> UUID {
        let baseX = near?.x ?? 40
        let baseY = near?.y ?? 60
        let node = CanvasNode(
            kind: kind, title: title, prompt: prompt,
            x: baseX + 280 + Double(offsetIndex % 5) * 250,
            y: baseY + Double(offsetIndex / 5) * 290,
            status: .done, progress: 100,
            localResultFile: file)
        mutateProject(id: projectID) { project in
            project.nodes.append(node)
            if let connectFrom,
               project.nodes.contains(where: { $0.id == connectFrom }),
               !project.connections.contains(where: {
                   $0.from == connectFrom && $0.to == node.id
               }) {
                project.connections.append(
                    Connection(from: connectFrom, to: node.id))
            }
        }
        return node.id
    }

    /// 存为主体卡: download/copy the node's image into refs as a
    /// subject reference and create the card (+ canvas subject
    /// node). Returns the card, nil when the node has no image.
    func saveNodeAsSubject(projectID: UUID,
                           nodeID: UUID) async -> SubjectCard? {
        guard let node = node(projectID: projectID, nodeID: nodeID),
              node.kind == .image,
              let image = await MediaProcessing.loadNodeImage(
                  node, refsDir: refsDir),
              let file = MediaProcessing.saveImage(
                  image, refsDir: refsDir, prefix: "subject")
        else { return nil }
        let name = node.title.isEmpty ? "新主体" : node.title
        let card = SubjectCard(name: name, kind: "角色",
                               desc: node.prompt, refFiles: [file])
        let subjectNode = CanvasNode(
            kind: .subject, title: name, prompt: node.prompt,
            x: node.x + 280, y: node.y + 290, subjectID: card.id)
        mutateProject(id: projectID) { project in
            project.subjects.append(card)
            project.nodes.append(subjectNode)
        }
        return card
    }
}
