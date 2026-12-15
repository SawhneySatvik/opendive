import Foundation
import Vision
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
