import Foundation
import Vision
import CryptoKit
import Synchronization
import CoreGraphics
import OpenDiveCore

/// On-device text recognition (Vision). Used as a fallback/complement when the accessibility
/// tree is sparse (canvas apps, remote desktops, images of text).
public enum OCRService {
    public static func recognize(_ image: CGImage, screenRect: CGRect, accurate: Bool = false) throws -> [OCRSpan] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = accurate ? .accurate : .fast
        req.usesLanguageCorrection = accurate
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([req])
        return (req.results ?? []).compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            // Vision boxes are normalized with a bottom-left origin.
            let b = obs.boundingBox
            let r = CGRect(x: screenRect.minX + b.minX * screenRect.width,
                           y: screenRect.minY + (1 - b.maxY) * screenRect.height,
                           width: b.width * screenRect.width, height: b.height * screenRect.height)
            return OCRSpan(text: top.string, frame: r, confidence: Double(top.confidence))
        }
    }
}

/// One task-local result, never a retained screenshot. Fresh pixels are required
/// even on a hit. Geometry, scale or content changes force a new Vision request.
final class OCRCache: Sendable {
    private struct Key: Equatable, Sendable {
        let window: WindowSnapshot
        let id: UInt32
        let display: DisplayInfo
        let area: CGRect
        let width, height, stride, depth: Int
        let bitmap: UInt32
        let color: String?
        let targets: TargetedOCR
        let digest: SHA256.Digest
    }

    private let last = Mutex<(Key, [OCRSpan])?>(nil)

    func clear() { last.withLock { $0 = nil } }

    func read(_ frame: ScreenCaptureEngine.Capture, window: WindowSnapshot?,
              targets: TargetedOCR = TargetedOCR(),
              recognize: (CGImage, CGRect) throws -> [OCRSpan] = { try OCRService.recognize($0, screenRect: $1) },
              accurate: (CGImage, CGRect) throws -> [OCRSpan] = { try OCRService.recognize($0, screenRect: $1, accurate: true) })
        throws -> (spans: [OCRSpan], hit: Bool, crops: Int, cropMs: Double) {
        let image = frame.image
        guard let window, window.isFocused, let id = frame.windowID, window.windowID == nil || window.windowID == id,
              let bytes = image.dataProvider?.data else {
            clear()
            return (try recognize(image, frame.area), false, 0, 0)
        }
        let key = Key(window: window, id: id, display: frame.display, area: frame.area,
                      width: image.width, height: image.height, stride: image.bytesPerRow, depth: image.bitsPerPixel,
                      bitmap: image.bitmapInfo.rawValue, color: image.colorSpace?.name as String?,
                      targets: targets, digest: SHA256.hash(data: bytes as Data))
        if let cached = last.withLock({ $0?.0 == key ? $0?.1 : nil }) { return (cached, true, 0, 0) }
        let fast = try recognize(image, frame.area)
        try Task.checkCancellation()
        let clock = SystemMonotonicClock()
        let start = clock.nowNs()
        let result = try targets.refine(fast, image: image, area: frame.area, accurate: accurate)
        let ms = clock.nowNs().msSince(start)
        last.withLock { $0 = (key, result.spans) }
        return (result.spans, false, result.crops, ms)
    }
}
