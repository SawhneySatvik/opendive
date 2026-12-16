import Foundation
import CoreGraphics
import OpenDiveCore

/// Geometry is supplied by Accessibility. OCR can add an untrusted hint, never
/// rename a control or turn recognized text into a clickable target.
struct TargetedOCR: Equatable, Sendable {
    struct Control: Equatable, Sendable {
        let id: ElementID
        let rect: CGRect
    }

    private var controls: [Control] = []
    private var excluded: [CGRect] = []
    private static let roles: Set<String> = ["AXButton", "AXCheckBox", "AXRadioButton", "AXSwitch",
                                              "AXPopUpButton", "AXLink", "AXTab", "AXDisclosureTriangle"]

    init() {}

    init(elements: [UIElementSnapshot], window: WindowSnapshot, area: CGRect) {
        guard window.isFocused, !window.isModal, !area.isEmpty else { return }
        let visible = elements.filter { $0.window == 0 && $0.pid == window.appPID }
        let sensitive = visible.filter { $0.isSecure || $0.isEditableText }
        guard !sensitive.contains(where: { $0.isSecure && $0.frame == nil }) else { return }
        excluded = sensitive.compactMap(\.frame)
        for e in visible where Self.roles.contains(e.role) && e.isEnabled && !e.isSecure {
            guard [e.title, e.label].allSatisfy({ ($0 ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                  let r = e.frame, area.contains(r), window.frame.contains(r),
                  (16...420).contains(r.width), (12...120).contains(r.height),
                  !visible.contains(where: { other in
                      other.id != e.id && (other.isActionable || other.isSecure) && other.frame?.intersects(r) == true
                  }) else { continue }
            controls.append(Control(id: e.id, rect: r))
            if controls.count == 12 { break }
        }
    }

    private func inside(_ span: OCRSpan, _ rect: CGRect) -> Bool {
        !span.frame.isEmpty && rect.contains(span.frame)
    }

    /// Use the actual image-to-global ratio, including on resized or clipped
    /// secondary displays. Map the pixel-aligned crop back to the same points.
    static func crop(_ rect: CGRect, image: CGImage, area: CGRect) -> (CGImage, CGRect)? {
        guard area.contains(rect), !rect.isEmpty, !area.isEmpty else { return nil }
        let sx = CGFloat(image.width) / area.width, sy = CGFloat(image.height) / area.height
        let pixels = rect.offsetBy(dx: -area.minX, dy: -area.minY)
            .applying(.init(scaleX: sx, y: sy)).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !pixels.isEmpty, pixels.width * pixels.height <= 400_000,
              let cropped = image.cropping(to: pixels) else { return nil }
        let points = pixels.applying(.init(scaleX: 1 / sx, y: 1 / sy)).offsetBy(dx: area.minX, dy: area.minY)
        return (cropped, points)
    }

    func refine(_ spans: [OCRSpan], image: CGImage, area: CGRect,
                accurate: (CGImage, CGRect) throws -> [OCRSpan]) throws -> (spans: [OCRSpan], crops: Int) {
        guard !controls.isEmpty else { return (spans, 0) }
        let pixelsPerPoint = CGFloat(image.height) / area.height
        var result = spans
        var retry: [Control] = []
        for control in controls {
            let indices = spans.indices.filter { inside(spans[$0], control.rect) }
            // Fast Vision commonly reports 0.5 even for clear controls. Test
            // character height in actual captured pixels, not display points.
            if indices.isEmpty || indices.contains(where: {
                spans[$0].confidence < 0.5 || spans[$0].frame.height * pixelsPerPoint < 12
                    || spans[$0].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }) {
                retry.append(control)
            } else {
                for index in indices { result[index].nearControl = control.id }
            }
        }
        var count = 0
        // Combine adjacent buttons, but never expand a retry across an input field.
        while !retry.isEmpty && count < 2 {
            try Task.checkCancellation()
            var group = [retry.removeFirst()]
            var bounds = group[0].rect
            for candidate in retry {
                let combined = bounds.union(candidate.rect)
                if combined.width <= 440, combined.height <= 220,
                   bounds.insetBy(dx: -32, dy: -32).intersects(candidate.rect),
                   !excluded.contains(where: { $0.intersects(combined) }) {
                    group.append(candidate)
                    bounds = combined
                }
            }
            retry.removeAll { group.contains($0) }
            guard let (crop, screenRect) = Self.crop(bounds, image: image, area: area),
                  !excluded.contains(where: { $0.intersects(screenRect) }) else { continue }
            count += 1
            guard let recognized = try? accurate(crop, screenRect) else { continue }
            for control in group {
                let replacements = recognized.filter { inside($0, control.rect) && $0.confidence >= 0.7 &&
                    !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                guard !replacements.isEmpty else { continue }
                // Never discard a warning from the first pass because the
                // accurate recognizer read something different.
                let warnings = result.filter { original in
                    guard inside(original, control.rect),
                          !replacements.contains(where: { $0.text == original.text }) else { return false }
                    return RiskClassifier.consequentialMatch(original.text) != nil ||
                        RiskClassifier.securityTerms.contains { original.text.lowercased().contains($0) }
                }
                result.removeAll { inside($0, control.rect) }
                for var span in warnings {
                    span.nearControl = control.id
                    result.append(span)
                }
                for var span in replacements {
                    span.nearControl = control.id
                    result.append(span)
                }
            }
        }
        try Task.checkCancellation()
        return (result, count)
    }
}
