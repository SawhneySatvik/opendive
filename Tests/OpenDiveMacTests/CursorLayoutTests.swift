import Foundation
import Testing
import OpenDiveMac

@Suite struct CursorLayoutTests {
    @Test func placementAvoidsTargetAndEdges() throws {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 500)
        for x in [1.0, 90, 400, 780, 799] {
            for y in [1.0, 24, 250, 480, 499] {
                let p = CGPoint(x: x, y: y)
                let target = CGRect(x: x - 82, y: y - 15, width: 164, height: 30)
                let box = try #require(CursorLayout.label(at: p, size: CGSize(width: 260, height: 30), target: target, bounds: bounds))
                #expect(bounds.insetBy(dx: 8, dy: 8).contains(box))
                #expect(!box.intersects(target))
            }
        }
    }

    @Test func neighbouringDisplayAndScaledSimulation() {
        let p = CGPoint(x: -60, y: 80)
        let left = CGPoint(x: -1440, y: -220)
        for scale in [0.5, 1.0, 2.0] {
            let local = CursorLayout.local(p, origin: left, scale: scale)
            #expect(local == CGPoint(x: 1380 * scale, y: 300 * scale))
        }
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: 170, height: 30)
        #expect(CursorLayout.label(at: p, size: size, target: nil, bounds: screen) == nil)
        #expect(CursorLayout.label(at: .zero, size: size, target: screen, bounds: screen) == nil)
    }

    @Test func arcKeepsHotspotOnScreenAndLandsExactly() {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 720)
        let p = CGPoint(x: 2, y: 1), end = CGPoint(x: 1199, y: 1)
        for i in 0...30 {
            #expect(bounds.contains(CursorLayout.position(from: p, to: end, fraction: CGFloat(i)/30, bounds: bounds)))
        }
        #expect(CursorLayout.position(from: p, to: end, fraction: 1, bounds: bounds) == end)
    }
}
