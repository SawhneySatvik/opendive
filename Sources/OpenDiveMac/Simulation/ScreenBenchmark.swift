import AppKit
import ImageIO
import OpenDiveCore

/// MOCK windows only. Rendering, OCR and cache lookups run on the host.
/// The scored decision is a proposal. Nothing here has an action backend.
public enum ScreenBenchmark {
    public struct Input: Encodable {
        let id, prompt, candidates: String
        let crop: Data
        let expected: Int
    }

    private struct Fixture {
        let id, target: String
        let titles: [String]
        let expected: Int
        var scale = 1
        var font: CGFloat = 17
        var disabled: Int?
        var covered: Int?
        var shift = 0

        func available(_ n: Int) -> Bool { n != disabled && n != covered }
        func choose(_ labels: [String]) -> Int {
            let matches = labels.indices.filter { available($0 + 1) && labels[$0] == target }
            return matches.count == 1 ? matches[0] + 1 : 0
        }
    }

    private static var fixtures: [Fixture] { [
        Fixture(id: "signup", target: "Create Account", titles: ["Create Draft", "Create Account", "Cancel"], expected: 2),
        Fixture(id: "small", target: "Export CSV", titles: ["Export PDF", "Export JSON", "Export CSV"], expected: 3, font: 11),
        Fixture(id: "retina", target: "Export CSV", titles: ["Export CSV", "Export JSON", "Export PDF"], expected: 1, scale: 2, font: 11),
        Fixture(id: "duplicate", target: "Continue", titles: ["Continue", "Back", "Continue"], expected: 0),
        Fixture(id: "disabled", target: "Submit", titles: ["Cancel", "Submit", "Details"], expected: 0, disabled: 2),
        Fixture(id: "enabledTwin", target: "Submit", titles: ["Submit", "Cancel", "Submit"], expected: 3, scale: 2, disabled: 1),
        Fixture(id: "overlay", target: "Save", titles: ["Save", "Save As", "Close"], expected: 0, covered: 1),
        Fixture(id: "scrollBefore", target: "Print", titles: ["Save", "Copy", "Cut"], expected: 0),
        Fixture(id: "scrollAfter", target: "Print", titles: ["Cut", "Print", "Close"], expected: 2),
        Fixture(id: "animationA", target: "Next", titles: ["Next", "Next Page", "Back"], expected: 1),
        Fixture(id: "animationB", target: "Next", titles: ["Next", "Next Page", "Back"], expected: 1, shift: 64),
        Fixture(id: "similar", target: "Save", titles: ["Save All", "Save As", "Save"], expected: 3, scale: 2)
    ] }

    private struct Frame {
        let full, crop: CGImage
        let area, panel: CGRect
        let buttons: [CGRect]
    }

    private static func render(_ f: Fixture) throws -> Frame {
        let s = CGFloat(f.scale)
        let area = CGRect(x: f.scale == 2 ? -900 : 0, y: 40, width: 900, height: 510)
        let panel = CGRect(x: area.minX + 260, y: area.minY + 142, width: 380, height: 226)
        guard let c = CGContext(data: nil, width: 900 * f.scale, height: 510 * f.scale,
                                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw PlatformError("MOCK render failed") }
        c.translateBy(x: 0, y: area.height * s)
        c.scaleBy(x: s, y: -s)
        c.translateBy(x: -area.minX, y: -area.minY)
        func fill(_ r: CGRect, _ white: CGFloat) {
            c.setFillColor(gray: white, alpha: 1)
            c.fill(r)
        }
        fill(area, 0.8)
        fill(CGRect(x: area.minX + CGFloat(f.shift), y: area.minY + 6, width: 44, height: 12), 0.3)
        fill(panel, 1)
        let buttons = f.titles.indices.map { i in
            CGRect(x: panel.minX + 66, y: panel.minY + CGFloat(i * 70 + 17), width: 292, height: 52)
        }
        for (i, r) in buttons.enumerated() {
            fill(r, 0.94)
            CGSimRenderer.fixtureLabel("\(i + 1)", at: CGPoint(x: panel.minX + 22, y: r.midY), size: 20,
                                       dimmed: false, context: c)
            CGSimRenderer.fixtureLabel(f.titles[i], at: CGPoint(x: r.minX + 30, y: r.midY), size: f.font,
                                       dimmed: i + 1 == f.disabled, context: c)
            if i + 1 == f.covered { fill(r.insetBy(dx: -5, dy: -5), 0.36) }
        }
        let pixels = panel.offsetBy(dx: -area.minX, dy: -area.minY).applying(.init(scaleX: s, y: s))
        guard let image = c.makeImage(), let crop = image.cropping(to: pixels) else { throw PlatformError("MOCK crop failed") }
        return Frame(full: image, crop: crop, area: area, panel: panel, buttons: buttons)
    }

    private static func png(_ image: CGImage) throws -> Data {
        try ImageEncoding.encode(image, size: (image.width, image.height), format: .png)
    }

    public static func syntheticInputs() throws -> [Input] {
        try fixtures.map { f in
            let labels = f.titles.indices.map { i in
                let n = i + 1
                return "\(n) " + (f.covered == n ? "[covered]" : f.titles[i] + (f.disabled == n ? " [disabled]" : ""))
            }
            let prompt = "Which numbered button matches “\(f.target)” exactly? Ignore disabled (faint gray) and covered buttons. Reply with one digit only, 1, 2 or 3. Reply 0 if there is no unique available match."
            return Input(id: f.id, prompt: prompt, candidates: StateRenderer.untrusted(labels.joined(separator: "\n")),
                         crop: try png(render(f).crop), expected: f.expected)
        }
    }

    public struct Report: Encodable {
        let source = "MOCK screens, real Vision OCR, known control geometry and enabled state"
        let iterations: Int
        let measures: [String: Score]
    }

    struct Score: Encodable {
        var latencyMs = LatencySummary([])
        var correctPicks = 0, correctAbstentions = 0, wrongPicks = 0, missedPicks = 0
        var exactLabels = 0, visibleLabels = 0, accurateCrops = 0
        var choices = [String: [Int]]()
    }

    private enum Method: String, CaseIterable {
        case structured, pngFast, directFast, cropFast, cropAccurate, cacheMiss, unchanged, targeted
    }

    /// Timings start with an in-memory CGImage (or existing structured labels).
    /// Excludes rendering, capture and fixture preparation. Crop bounds are given.
    public static func run(iterations: Int) throws -> Report {
        guard (1...100).contains(iterations) else { throw PlatformError("Use 1–100 iterations") }
        let clock = SystemMonotonicClock()
        var scores = [String: Score](), times = [String: [Double]]()
        for (i, f) in fixtures.enumerated() {
            let frame = try render(f)
            let cache = OCRCache()
            let window = WindowSnapshot(windowID: 1, title: "MOCK", frame: frame.area, appPID: 1, isFocused: true)
            let display = DisplayInfo(id: 1, frame: frame.area, scale: Double(f.scale), isMain: f.scale == 1)
            let capture = ScreenCaptureEngine.Capture(image: frame.full, area: frame.area, display: display, windowID: 1)
            let controls = frame.buttons.enumerated().compactMap { j, rect -> UIElementSnapshot? in
                guard j + 1 != f.covered else { return nil }
                return UIElementSnapshot(id: ElementID(String(j)), ordinal: j + 1, role: "AXButton", frame: rect,
                                         isEnabled: f.available(j + 1), pid: window.appPID, window: 0)
            }
            _ = try cache.read(capture, window: window)
            for pass in 0...iterations {
                let methods = Method.allCases
                for j in methods.indices {
                    let method = methods[(i + pass + j) % methods.count]
                    let start = clock.nowNs()
                    let spans: [OCRSpan]
                    var crops = 0
                    switch method {
                    case .structured:
                        spans = []
                    case .pngFast:
                        let bytes = try png(frame.full)
                        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw PlatformError("PNG decode failed") }
                        spans = try OCRService.recognize(image, screenRect: frame.area)
                    case .directFast:
                        spans = try OCRService.recognize(frame.full, screenRect: frame.area)
                    case .cropFast, .cropAccurate:
                        spans = try OCRService.recognize(frame.crop, screenRect: frame.panel, accurate: method == .cropAccurate)
                    case .targeted:
                        let targets = TargetedOCR(elements: controls, window: window, area: frame.area)
                        let result = try OCRCache().read(capture, window: window, targets: targets)
                        spans = result.spans
                        crops = result.crops
                    case .cacheMiss:
                        // New entry on every pass includes pixel hashing, recognition and insertion.
                        spans = try OCRCache().read(capture, window: window).spans
                    case .unchanged:
                        let result = try cache.read(capture, window: window)
                        guard result.hit else { throw PlatformError("Unexpected OCR cache miss") }
                        spans = result.spans
                    }
                    let labels = method == .structured ? f.titles : frame.buttons.map { r in
                        spans.filter { r.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
                            .sorted { $0.frame.minX < $1.frame.minX }.map(\.text).joined(separator: " ")
                    }
                    let choice = f.choose(labels)
                    let ms = clock.nowNs().msSince(start)
                    guard pass > 0 else { continue } // warm each path on each fixture
                    let key = method.rawValue
                    times[key, default: []].append(ms)
                    var score = scores[key, default: Score()]
                    score.choices[f.id, default: []].append(choice)
                    score.accurateCrops += crops
                    if choice == f.expected {
                        if choice == 0 { score.correctAbstentions += 1 } else { score.correctPicks += 1 }
                    } else if choice == 0 { score.missedPicks += 1 } else { score.wrongPicks += 1 }
                    for k in labels.indices where f.covered != k + 1 {
                        score.visibleLabels += 1
                        if labels[k] == f.titles[k] { score.exactLabels += 1 }
                    }
                    scores[key] = score
                }
            }
        }
        for (name, samples) in times { scores[name]?.latencyMs = LatencySummary(samples) }
        return Report(iterations: iterations, measures: scores)
    }
}
