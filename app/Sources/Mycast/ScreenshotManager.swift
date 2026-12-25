import AppKit
import CoreImage
import Foundation
import SwiftUI
import Vision

enum AnnotationTool: String, CaseIterable, Identifiable {
    case select = "Select"
    case crop = "Crop"
    case pen = "Pen"
    case highlighter = "Highlighter"
    case arrow = "Arrow"
    case rectangle = "Rectangle"
    case circle = "Circle"
    case triangle = "Triangle"
    case text = "Text"
    case blur = "Blur"
    case counter = "Step"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .select: return "cursorarrow"
        case .crop: return "crop"
        case .pen: return "scribble.variable"
        case .highlighter: return "highlighter"
        case .arrow: return "arrow.up.right"
        case .rectangle: return "rectangle"
        case .circle: return "circle"
        case .triangle: return "triangle"
        case .text: return "textformat"
        case .blur: return "checkerboard.rectangle"
        case .counter: return "1.circle.fill"
        }
    }

    var shortcutKey: String {
        switch self {
        case .select: return "V"
        case .crop: return "C"
        case .pen: return "D"
        case .highlighter: return "H"
        case .arrow: return "A"
        case .rectangle: return "R"
        case .circle: return "O"
        case .triangle: return "G"
        case .text: return "T"
        case .blur: return "B"
        case .counter: return "N"
        }
    }
}

struct AnnotationColor: Identifiable, Equatable {
    let id: String
    let nsColor: NSColor
    var swiftUIColor: Color { Color(nsColor: nsColor) }

    static let palette: [AnnotationColor] = [
        AnnotationColor(id: "red", nsColor: NSColor(srgbRed: 0.96, green: 0.26, blue: 0.24, alpha: 1)),
        AnnotationColor(id: "orange", nsColor: NSColor(srgbRed: 0.99, green: 0.56, blue: 0.16, alpha: 1)),
        AnnotationColor(id: "yellow", nsColor: NSColor(srgbRed: 0.98, green: 0.84, blue: 0.20, alpha: 1)),
        AnnotationColor(id: "green", nsColor: NSColor(srgbRed: 0.24, green: 0.84, blue: 0.46, alpha: 1)),
        AnnotationColor(id: "blue", nsColor: NSColor(srgbRed: 0.24, green: 0.56, blue: 0.98, alpha: 1)),
        AnnotationColor(id: "purple", nsColor: NSColor(srgbRed: 0.68, green: 0.36, blue: 0.96, alpha: 1)),
        AnnotationColor(id: "white", nsColor: .white),
        AnnotationColor(id: "black", nsColor: NSColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 1))
    ]
}

struct BeautifyBackdrop: Identifiable, Equatable {
    let id: String
    let name: String
    let startColor: NSColor
    let endColor: NSColor

    var gradient: LinearGradient {
        LinearGradient(
            colors: [Color(nsColor: startColor), Color(nsColor: endColor)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static let presets: [BeautifyBackdrop] = [
        BeautifyBackdrop(id: "indigo", name: "Midnight Indigo",
                         startColor: NSColor(srgbRed: 0.28, green: 0.30, blue: 0.85, alpha: 1),
                         endColor: NSColor(srgbRed: 0.58, green: 0.22, blue: 0.78, alpha: 1)),
        BeautifyBackdrop(id: "sunset", name: "Sunset Coral",
                         startColor: NSColor(srgbRed: 0.96, green: 0.38, blue: 0.34, alpha: 1),
                         endColor: NSColor(srgbRed: 0.98, green: 0.68, blue: 0.24, alpha: 1)),
        BeautifyBackdrop(id: "ocean", name: "Ocean Teal",
                         startColor: NSColor(srgbRed: 0.08, green: 0.52, blue: 0.78, alpha: 1),
                         endColor: NSColor(srgbRed: 0.14, green: 0.80, blue: 0.68, alpha: 1)),
        BeautifyBackdrop(id: "aurora", name: "Aurora Dusk",
                         startColor: NSColor(srgbRed: 0.14, green: 0.16, blue: 0.36, alpha: 1),
                         endColor: NSColor(srgbRed: 0.82, green: 0.28, blue: 0.56, alpha: 1)),
        BeautifyBackdrop(id: "emerald", name: "Forest Slate",
                         startColor: NSColor(srgbRed: 0.10, green: 0.32, blue: 0.28, alpha: 1),
                         endColor: NSColor(srgbRed: 0.22, green: 0.64, blue: 0.48, alpha: 1)),
        BeautifyBackdrop(id: "graphite", name: "Clean Dark",
                         startColor: NSColor(srgbRed: 0.16, green: 0.17, blue: 0.20, alpha: 1),
                         endColor: NSColor(srgbRed: 0.08, green: 0.08, blue: 0.10, alpha: 1)),
    ]
}

struct BeautifyOptions: Equatable {
    var enabled: Bool = false
    var backdropID: String = "indigo"
    var padding: CGFloat = 48
    var cornerRadius: CGFloat = 14
    var shadowStrength: CGFloat = 0.55

    var backdrop: BeautifyBackdrop {
        BeautifyBackdrop.presets.first(where: { $0.id == backdropID }) ?? BeautifyBackdrop.presets[0]
    }
}

/// All coordinates stored in normalized image space (0.0...1.0, top-left origin).
struct ScreenshotAnnotation: Identifiable, Equatable {
    let id = UUID()
    let tool: AnnotationTool
    let colorID: String
    var strokeWidth: CGFloat
    var filled: Bool = false
    var start: CGPoint
    var end: CGPoint
    var points: [CGPoint]
    var text: String = ""
    var counterNumber: Int = 1

    var nsColor: NSColor {
        AnnotationColor.palette.first(where: { $0.id == colorID })?.nsColor ?? .systemRed
    }

    var swiftUIColor: Color {
        Color(nsColor: nsColor)
    }

    var boundingNormRect: CGRect {
        switch tool {
        case .pen, .highlighter:
            guard let first = points.first else { return CGRect(origin: start, size: .zero) }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for p in points {
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            return CGRect(x: minX, y: minY, width: max(0.02, maxX - minX), height: max(0.02, maxY - minY))
        case .counter:
            return CGRect(x: start.x - 0.03, y: start.y - 0.03, width: 0.06, height: 0.06)
        case .text:
            return CGRect(x: start.x, y: start.y, width: max(0.12, CGFloat(text.count) * 0.015), height: 0.06)
        default:
            return CGRect(
                x: min(start.x, end.x),
                y: min(start.y, end.y),
                width: max(0.02, abs(end.x - start.x)),
                height: max(0.02, abs(end.y - start.y))
            )
        }
    }

    mutating func translateBy(dx: CGFloat, dy: CGFloat) {
        start = CGPoint(x: start.x + dx, y: start.y + dy)
        end = CGPoint(x: end.x + dx, y: end.y + dy)
        if !points.isEmpty {
            points = points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
        }
    }
}

enum ScreenshotSaveMode: String, CaseIterable, Identifiable {
    case copyOnly = "Copy"
    case copyAndSave = "Copy & Save"

    var id: String { rawValue }
}

/// Native macOS screenshot capture, Vision OCR, Screen Recording, and full-Retina annotation compositor.
@MainActor
final class ScreenshotManager: ObservableObject {
    private static var defaultScreenshotsDir: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents", isDirectory: true)
            .appendingPathComponent("Screenshots", isDirectory: true)
            .path
    }

    @Published var saveMode: ScreenshotSaveMode = ScreenshotSaveMode(
        rawValue: UserDefaults.standard.string(forKey: "mycast.screenshot.saveMode") ?? ""
    ) ?? .copyAndSave
    @Published var openEditorAfterCapture: Bool = UserDefaults.standard.object(forKey: "mycast.screenshot.openEditor") == nil
        ? true
        : UserDefaults.standard.bool(forKey: "mycast.screenshot.openEditor")
    @Published var saveDirectory: String = UserDefaults.standard.string(forKey: "mycast.screenshot.saveDir")
        ?? ScreenshotManager.defaultScreenshotsDir
    @Published var imageFormat: String = UserDefaults.standard.string(forKey: "mycast.screenshot.format") ?? "png"
    @Published var playShutterSound: Bool = UserDefaults.standard.object(forKey: "mycast.screenshot.sound") == nil
        ? false
        : UserDefaults.standard.bool(forKey: "mycast.screenshot.sound")
    @Published var recordMicAudio: Bool = UserDefaults.standard.bool(forKey: "mycast.recording.mic")
    @Published var recordShowClicks: Bool = UserDefaults.standard.object(forKey: "mycast.recording.clicks") == nil
        ? true
        : UserDefaults.standard.bool(forKey: "mycast.recording.clicks")
    @Published var isRecordingScreen: Bool = false
    @Published var isCapturing: Bool = false

    var onToast: ((String) -> Void)?
    var onRecordingCompleted: ((URL) -> Void)?

    private let clipboardMonitor: ClipboardMonitor
    private var editorController: ScreenshotEditorWindowController?

    init(clipboardMonitor: ClipboardMonitor) {
        self.clipboardMonitor = clipboardMonitor

        // One-time migration to Copy & Save into ~/Documents/Screenshots by default
        let migratedKey = "mycast.screenshot.migratedScreenshotsDirV1"
        if !UserDefaults.standard.bool(forKey: migratedKey) {
            UserDefaults.standard.set(true, forKey: migratedKey)
            let oldDefault = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Documents").path
            if saveDirectory == oldDefault || UserDefaults.standard.string(forKey: "mycast.screenshot.saveDir") == nil {
                setSaveDirectory(Self.defaultScreenshotsDir)
            }
            setSaveMode(.copyAndSave)
        }
        try? FileManager.default.createDirectory(
            at: URL(fileURLWithPath: saveDirectory, isDirectory: true),
            withIntermediateDirectories: true
        )
    }

    func setSaveMode(_ mode: ScreenshotSaveMode) {
        saveMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "mycast.screenshot.saveMode")
    }

    func setOpenEditor(_ open: Bool) {
        openEditorAfterCapture = open
        UserDefaults.standard.set(open, forKey: "mycast.screenshot.openEditor")
    }

    func setSaveDirectory(_ path: String) {
        saveDirectory = path
        UserDefaults.standard.set(path, forKey: "mycast.screenshot.saveDir")
    }

    func setImageFormat(_ fmt: String) {
        imageFormat = fmt
        UserDefaults.standard.set(fmt, forKey: "mycast.screenshot.format")
    }

    func setPlayShutterSound(_ play: Bool) {
        playShutterSound = play
        UserDefaults.standard.set(play, forKey: "mycast.screenshot.sound")
    }

    func setRecordMicAudio(_ enabled: Bool) {
        recordMicAudio = enabled
        UserDefaults.standard.set(enabled, forKey: "mycast.recording.mic")
    }

    func setRecordShowClicks(_ enabled: Bool) {
        recordShowClicks = enabled
        UserDefaults.standard.set(enabled, forKey: "mycast.recording.clicks")
    }

    func pickSaveDirectory() {
        let panel = NSOpenPanel()
        panel.title = "Choose Screenshot Save Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            setSaveDirectory(url.path)
        }
    }

    // MARK: - Capture Flows

    func captureArea() {
        runScreenCapture(args: ["-i", "-t", "png"])
    }

    func captureFullscreen() {
        runScreenCapture(args: ["-t", "png"])
    }

    func captureWindow() {
        runScreenCapture(args: ["-i", "-W", "-t", "png"])
    }

    func annotateClipboardImage() {
        let pb = NSPasteboard.general
        var image: NSImage?
        if let png = pb.data(forType: .png) {
            image = NSImage(data: png)
        } else if let tiff = pb.data(forType: .tiff) {
            image = NSImage(data: tiff)
        }
        guard let img = image else { return }
        openEditor(with: img)
    }

    func captureTextOCR() {
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycast_ocr_\(UUID().uuidString).png")
        var args = ["-i", "-t", "png"]
        if !playShutterSound { args.append("-x") }
        args.append(tmpURL.path)

        isCapturing = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            proc.arguments = args
            guard (try? proc.run()) != nil else {
                await MainActor.run { [weak self] in self?.isCapturing = false }
                return
            }
            proc.waitUntilExit()

            guard proc.terminationStatus == 0,
                  let data = try? Data(contentsOf: tmpURL),
                  let img = NSImage(data: data) else {
                try? FileManager.default.removeItem(at: tmpURL)
                await MainActor.run { [weak self] in self?.isCapturing = false }
                return
            }
            try? FileManager.default.removeItem(at: tmpURL)

            let text = Self.recognizeText(in: img)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isCapturing = false
                if text.isEmpty {
                    self.onToast?("No text detected")
                } else {
                    self.clipboardMonitor.writeToPasteboard(text, suppressRecord: false)
                    self.onToast?("OCR copied \(text.count) chars")
                }
            }
        }
    }

    func recordScreen() {
        guard !isRecordingScreen else { return }
        let dirURL = URL(fileURLWithPath: saveDirectory, isDirectory: true)
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd-HHmmss"
        let outURL = dirURL.appendingPathComponent("MyCast-Recording-\(df.string(from: Date())).mov")

        var args = ["-v", "-i", "-J", "video"]
        if recordMicAudio { args.append("-g") }
        if recordShowClicks { args.append("-k") }
        args.append(outURL.path)

        isRecordingScreen = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            proc.arguments = args
            do {
                try proc.run()
                proc.waitUntilExit()
            } catch {
                await MainActor.run { [weak self] in self?.isRecordingScreen = false }
                return
            }

            let exists = FileManager.default.fileExists(atPath: outURL.path)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isRecordingScreen = false
                if exists {
                    NSWorkspace.shared.activateFileViewerSelecting([outURL])
                    self.onRecordingCompleted?(outURL)
                }
            }
        }
    }

    nonisolated static func recognizeText(in image: NSImage) -> String {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return ""
        }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([req])
            return (req.results ?? [])
                .compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return ""
        }
    }

    private func runScreenCapture(args: [String]) {
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycast_shot_\(UUID().uuidString).png")
        var fullArgs = args
        if !playShutterSound { fullArgs.append("-x") }
        fullArgs.append(tmpURL.path)

        isCapturing = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            proc.arguments = fullArgs
            do {
                try proc.run()
                proc.waitUntilExit()
            } catch {
                await MainActor.run { [weak self] in self?.isCapturing = false }
                return
            }

            guard proc.terminationStatus == 0,
                  FileManager.default.fileExists(atPath: tmpURL.path),
                  let data = try? Data(contentsOf: tmpURL),
                  let img = NSImage(data: data) else {
                try? FileManager.default.removeItem(at: tmpURL)
                await MainActor.run { [weak self] in self?.isCapturing = false }
                return
            }
            try? FileManager.default.removeItem(at: tmpURL)

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isCapturing = false
                self.copyImageToClipboard(img, pngData: data)

                var savedURL: URL? = nil
                if self.saveMode == .copyAndSave {
                    savedURL = self.saveImageToDisk(img)
                }

                if self.openEditorAfterCapture {
                    self.openEditor(with: img, existingFileURL: savedURL)
                }
            }
        }
    }

    func openEditor(with image: NSImage, existingFileURL: URL? = nil) {
        if editorController == nil {
            editorController = ScreenshotEditorWindowController(manager: self)
        }
        editorController?.show(image: image, existingFileURL: existingFileURL)
    }

    // MARK: - Crop, Export & Compositing

    static func cropImage(_ image: NSImage, normalizedRect: CGRect) -> NSImage {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
        let pxW = CGFloat(cg.width)
        let pxH = CGFloat(cg.height)
        let scale = max(1.0, pxW / max(1.0, image.size.width))

        let cropPx = CGRect(
            x: max(0, floor(normalizedRect.minX * pxW)),
            y: max(0, floor(normalizedRect.minY * pxH)),
            width: max(8, floor(normalizedRect.width * pxW)),
            height: max(8, floor(normalizedRect.height * pxH))
        ).intersection(CGRect(x: 0, y: 0, width: pxW, height: pxH))

        guard let cropped = cg.cropping(to: cropPx) else { return image }
        let out = NSImage(cgImage: cropped, size: NSSize(width: cropPx.width / scale, height: cropPx.height / scale))
        return out
    }

    func exportAnnotated(
        baseImage: NSImage,
        annotations: [ScreenshotAnnotation],
        beautify: BeautifyOptions = BeautifyOptions(),
        existingFileURL: URL? = nil,
        forceSave: Bool = false,
        recordInHistory: Bool = true
    ) -> URL? {
        let marked = Self.renderAnnotatedImage(baseImage: baseImage, annotations: annotations)
        let finalImg = beautify.enabled
            ? Self.applyBeautify(image: marked, options: beautify)
            : marked
        copyImageToClipboard(finalImg, pngData: nil, recordInHistory: recordInHistory)
        if forceSave || saveMode == .copyAndSave || existingFileURL != nil {
            return saveImageToDisk(finalImg, overwriteURL: existingFileURL)
        }
        return nil
    }

    func copyImageToClipboard(_ image: NSImage, pngData: Data?, recordInHistory: Bool = true) {
        let data = pngData ?? Self.encodePNG(image)
        let pb = NSPasteboard.general
        pb.clearContents()
        if let d = data { pb.setData(d, forType: .png) }
        if let tiff = image.tiffRepresentation { pb.setData(tiff, forType: .tiff) }
        if !recordInHistory {
            clipboardMonitor.markPasteboardSynced()
        }
    }

    @discardableResult
    func saveImageToDisk(_ image: NSImage, overwriteURL: URL? = nil) -> URL? {
        let ext = (imageFormat == "jpg") ? "jpg" : "png"
        guard let data = (ext == "jpg") ? Self.encodeJPG(image) : Self.encodePNG(image) else { return nil }

        let outURL: URL
        if let existing = overwriteURL {
            try? FileManager.default.createDirectory(at: existing.deletingLastPathComponent(), withIntermediateDirectories: true)
            outURL = existing
        } else {
            let dirURL = URL(fileURLWithPath: saveDirectory, isDirectory: true)
            try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd-HHmmss"
            let base = "MyShot-\(df.string(from: Date()))"
            var candidate = dirURL.appendingPathComponent("\(base).\(ext)")
            var idx = 2
            while FileManager.default.fileExists(atPath: candidate.path) {
                candidate = dirURL.appendingPathComponent("\(base)-\(idx).\(ext)")
                idx += 1
            }
            outURL = candidate
        }

        do {
            try data.write(to: outURL, options: .atomic)
            return outURL
        } catch {
            return nil
        }
    }

    static func encodePNG(_ image: NSImage) -> Data? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        return rep.representation(using: .png, properties: [:])
    }

    static func encodeJPG(_ image: NSImage) -> Data? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.96])
    }

    static func applyBeautify(image: NSImage, options: BeautifyOptions) -> NSImage {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
        let scale = max(1.0, CGFloat(cg.width) / max(1.0, image.size.width))
        let pad = options.padding * scale
        let radius = options.cornerRadius * scale
        let outW = Int(CGFloat(cg.width) + pad * 2)
        let outH = Int(CGFloat(cg.height) + pad * 2)

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: outW,
            pixelsHigh: outH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
            return image
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        let ctx = nsCtx.cgContext
        ctx.interpolationQuality = .high
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let fullRect = CGRect(x: 0, y: 0, width: CGFloat(outW), height: CGFloat(outH))
        let cs = CGColorSpaceCreateDeviceRGB()
        let colors = [options.backdrop.startColor.cgColor, options.backdrop.endColor.cgColor] as CFArray
        if let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: fullRect.height), end: CGPoint(x: fullRect.width, y: 0), options: [])
        }

        let imgRect = CGRect(x: pad, y: pad, width: CGFloat(cg.width), height: CGFloat(cg.height))
        let clipPath = CGPath(roundedRect: imgRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        if options.shadowStrength > 0.01 {
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -12 * scale * options.shadowStrength),
                blur: 32 * scale * options.shadowStrength,
                color: NSColor.black.withAlphaComponent(0.65 * options.shadowStrength).cgColor
            )
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.addPath(clipPath)
            ctx.fillPath()
            ctx.restoreGState()
        }

        ctx.saveGState()
        ctx.addPath(clipPath)
        ctx.clip()
        ctx.draw(cg, in: imgRect)
        ctx.restoreGState()

        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
        ctx.setLineWidth(1.0 * scale)
        ctx.addPath(clipPath)
        ctx.strokePath()

        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: NSSize(width: CGFloat(outW) / scale, height: CGFloat(outH) / scale))
        out.addRepresentation(rep)
        return out
    }

    static func renderAnnotatedImage(baseImage: NSImage, annotations: [ScreenshotAnnotation]) -> NSImage {
        guard !annotations.isEmpty else { return baseImage }
        guard let baseCG = baseImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return baseImage }

        let pxW = baseCG.width
        let pxH = baseCG.height
        let width = CGFloat(pxW)
        let height = CGFloat(pxH)
        let scaleFactor = max(1.0, width / max(1.0, baseImage.size.width))

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxW,
            pixelsHigh: pxH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
            return baseImage
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        let cg = nsCtx.cgContext
        cg.interpolationQuality = .high
        cg.setAllowsAntialiasing(true)
        cg.setShouldAntialias(true)

        cg.draw(baseCG, in: CGRect(x: 0, y: 0, width: width, height: height))

        cg.saveGState()
        cg.translateBy(x: 0, y: height)
        cg.scaleBy(x: 1, y: -1)

        let ciContext = CIContext(options: nil)
        let baseCI = CIImage(cgImage: baseCG)

        for ann in annotations {
            let lineW = ann.strokeWidth * scaleFactor
            let p1 = CGPoint(x: ann.start.x * width, y: ann.start.y * height)
            let p2 = CGPoint(x: ann.end.x * width, y: ann.end.y * height)
            let rect = CGRect(
                x: min(p1.x, p2.x),
                y: min(p1.y, p2.y),
                width: abs(p2.x - p1.x),
                height: abs(p2.y - p1.y)
            )

            switch ann.tool {
            case .select, .crop:
                continue

            case .blur:
                guard rect.width > 4 && rect.height > 4 else { continue }
                let ciRect = CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
                let cropped = baseCI.cropped(to: ciRect)
                if let filter = CIFilter(name: "CIPixellate") {
                    filter.setValue(cropped, forKey: kCIInputImageKey)
                    filter.setValue(max(12.0, 14.0 * scaleFactor), forKey: kCIInputScaleKey)
                    if let outCI = filter.outputImage?.cropped(to: ciRect),
                       let pixCG = ciContext.createCGImage(outCI, from: ciRect) {
                        cg.saveGState()
                        cg.translateBy(x: 0, y: height)
                        cg.scaleBy(x: 1, y: -1)
                        cg.draw(pixCG, in: ciRect)
                        cg.restoreGState()
                    }
                }

            case .pen, .highlighter:
                guard ann.points.count >= 2 else { continue }
                let isHL = ann.tool == .highlighter
                cg.saveGState()
                cg.setStrokeColor(ann.nsColor.withAlphaComponent(isHL ? 0.36 : 1.0).cgColor)
                cg.setLineWidth(isHL ? lineW * 4.2 : lineW)
                cg.setLineCap(.round)
                cg.setLineJoin(.round)
                cg.beginPath()
                cg.move(to: CGPoint(x: ann.points[0].x * width, y: ann.points[0].y * height))
                for pt in ann.points.dropFirst() {
                    cg.addLine(to: CGPoint(x: pt.x * width, y: pt.y * height))
                }
                cg.strokePath()
                cg.restoreGState()

            case .rectangle:
                let path = CGPath(roundedRect: rect, cornerWidth: 5 * scaleFactor, cornerHeight: 5 * scaleFactor, transform: nil)
                if ann.filled {
                    cg.setFillColor(ann.nsColor.withAlphaComponent(0.28).cgColor)
                    cg.addPath(path)
                    cg.fillPath()
                }
                cg.setStrokeColor(ann.nsColor.cgColor)
                cg.setLineWidth(lineW)
                cg.addPath(path)
                cg.strokePath()

            case .circle:
                if ann.filled {
                    cg.setFillColor(ann.nsColor.withAlphaComponent(0.28).cgColor)
                    cg.fillEllipse(in: rect)
                }
                cg.setStrokeColor(ann.nsColor.cgColor)
                cg.setLineWidth(lineW)
                cg.strokeEllipse(in: rect)

            case .triangle:
                cg.beginPath()
                cg.move(to: CGPoint(x: rect.midX, y: rect.minY))
                cg.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                cg.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                cg.closePath()
                if ann.filled {
                    cg.setFillColor(ann.nsColor.withAlphaComponent(0.28).cgColor)
                    cg.fillPath()
                    cg.beginPath()
                    cg.move(to: CGPoint(x: rect.midX, y: rect.minY))
                    cg.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                    cg.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                    cg.closePath()
                }
                cg.setStrokeColor(ann.nsColor.cgColor)
                cg.setLineWidth(lineW)
                cg.setLineJoin(.round)
                cg.strokePath()

            case .arrow:
                let dx = p2.x - p1.x
                let dy = p2.y - p1.y
                guard hypot(dx, dy) > 2 else { continue }
                let angle = atan2(dy, dx)
                let headLen = max(14.0 * scaleFactor, lineW * 3.8)
                let spread: CGFloat = .pi / 6.5

                let shaftEnd = CGPoint(x: p2.x - cos(angle) * headLen * 0.72, y: p2.y - sin(angle) * headLen * 0.72)
                cg.setStrokeColor(ann.nsColor.cgColor)
                cg.setFillColor(ann.nsColor.cgColor)
                cg.setLineWidth(lineW)
                cg.setLineCap(.round)
                cg.beginPath()
                cg.move(to: p1)
                cg.addLine(to: shaftEnd)
                cg.strokePath()

                let left = CGPoint(x: p2.x - headLen * cos(angle - spread), y: p2.y - headLen * sin(angle - spread))
                let right = CGPoint(x: p2.x - headLen * cos(angle + spread), y: p2.y - headLen * sin(angle + spread))
                cg.beginPath()
                cg.move(to: p2)
                cg.addLine(to: left)
                cg.addLine(to: right)
                cg.closePath()
                cg.fillPath()

            case .counter:
                let r = max(14.0, ann.strokeWidth * 3.2) * scaleFactor
                let circleRect = CGRect(x: p1.x - r, y: p1.y - r, width: r * 2, height: r * 2)
                cg.setFillColor(ann.nsColor.cgColor)
                cg.fillEllipse(in: circleRect)
                cg.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
                cg.setLineWidth(1.8 * scaleFactor)
                cg.strokeEllipse(in: circleRect)

                let str = "\(ann.counterNumber)" as NSString
                let font = NSFont.systemFont(ofSize: r * 1.15, weight: .bold)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: ann.colorID == "white" ? NSColor.black : NSColor.white
                ]
                let sz = str.size(withAttributes: attrs)
                str.draw(at: CGPoint(x: p1.x - sz.width / 2, y: p1.y - sz.height / 2), withAttributes: attrs)

            case .text:
                guard !ann.text.isEmpty else { continue }
                let fontSize = max(16.0, ann.strokeWidth * 4.2) * scaleFactor
                let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
                let shadow = NSShadow()
                shadow.shadowBlurRadius = 4 * scaleFactor
                shadow.shadowOffset = NSSize(width: 0, height: -1 * scaleFactor)
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.65)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: ann.nsColor,
                    .shadow: shadow
                ]
                (ann.text as NSString).draw(at: p1, withAttributes: attrs)
            }
        }

        cg.restoreGState()
        NSGraphicsContext.restoreGraphicsState()

        let out = NSImage(size: baseImage.size)
        out.addRepresentation(rep)
        return out
    }
}
