import Testing
import Foundation
import CoreGraphics
import ImageIO
@testable import OpenDiveCore
@testable import OpenDiveMac

@Suite("macOS layer (no permissions required)")
struct MacLayerTests {
    func decode(_ data: Data) throws -> CGImage {
        let src = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
    }

    func practiceFrame(format: ImageEncoding.Format = .png) async throws -> (DesktopState, CGImage) {
        let sim = ScenarioSuite.practiceDesktop()
        let state = try await sim.observe(.semantic)
        let img = try CGSimRenderer(format: format).render(state, size: CGSize(width: 1440, height: 900), region: nil,
                                                            limits: .generic, preferredLongEdge: nil)
        return (state, try decode(img.data))
    }

    @Test func encodeRoundTripAndResize() async throws {
        let (_, cg) = try await practiceFrame()
        #expect(cg.width == 1440 && cg.height == 900)
        let jpeg = try ImageEncoding.encode(cg, size: (1024, 640), format: .jpeg)
        #expect(jpeg.starts(with: [0xFF, 0xD8]), "JPEG magic")
        let back = try decode(jpeg)
        #expect(back.width == 1024 && back.height == 640)
        let png = try ImageEncoding.encode(cg, size: (320, 200), format: .png)
        #expect(png.starts(with: [0x89, 0x50, 0x4E, 0x47]), "PNG magic")
    }

    @Test func grayDownsampleFeedsChangeDetector() async throws {
        let (_, cg) = try await practiceFrame()
        let g = try #require(ImageEncoding.gray(cg, width: 256, height: 160))
        #expect(g.width == 256 && g.height == 160 && g.pixels.count == 256 * 160)
        #expect(Set(g.pixels).count > 8, "a real frame is not uniform")
        var det = FrameChangeDetector()
        _ = det.ingest(TileSignature(image: g, cols: 32, rows: 20), hash: PerceptualHash.dHash(g))
        let same = det.ingest(TileSignature(image: g, cols: 32, rows: 20), hash: PerceptualHash.dHash(g))
        #expect(same.isDuplicate)
    }

    @Test func ocrReadsTheRenderedPracticeDesktop() async throws {
        let sim = ScenarioSuite.practiceDesktop()
        _ = try await sim.execute(AuthorizedActionFixture.open("Signup"), gate: AuthorizedActionFixture.gate, cursor: CursorMotion(speed: .instant))
        let state = try await sim.observe(.semantic)
        let img = try CGSimRenderer(format: .png).render(state, size: CGSize(width: 1440, height: 900), region: nil,
                                                          limits: .generic, preferredLongEdge: nil)
        let spans = try OCRService.recognize(try decode(img.data), screenRect: CGRect(x: 0, y: 0, width: 1440, height: 900), accurate: true)
        let text = spans.map(\.text).joined(separator: " ").lowercased()
        #expect(text.contains("create account"), "OCR text: \(text)")
        // Recognized boxes are mapped into screen coordinates.
        let span = try #require(spans.first { $0.text.lowercased().contains("create account") })
        #expect(CGRect(x: 0, y: 0, width: 1440, height: 900).contains(span.frame))
    }

    @Test func keyCodesCoverHotkeysAndShortcuts() throws {
        for k in ["return", "escape", "tab", "space", "a", "n", "s", "1", ".", "f5", "left"] {
            #expect(MacActionBackend.keyCode(k) != nil, "\(k)")
        }
        let settings = HotkeySettings()
        for s in [settings.summon, settings.pushToTalk, settings.emergencyStop] {
            let hk = try #require(HotkeyCenter.Hotkey(s), "\(s)")
            #expect(MacActionBackend.keyCode(hk.key) != nil, "\(s) → \(hk.key)")
        }
        #expect(HotkeyCenter.Hotkey("control+option+command+period")?.description == "⌃⌥⌘.")
        #expect(HotkeyCenter.Hotkey("option+space")?.description == "⌥Space")
    }

    @Test func voiceActivityDetectorHasHangover() {
        var vad = VoiceActivityDetector()
        var t: UInt64 = 0
        var events: [VoiceEvent] = []
        func feed(_ rms: Double, ms: Int) {
            for _ in 0..<(ms / 10) {
                t += 10_000_000
                if let e = vad.ingest(rms: rms, atNs: t) { events.append(e) }
            }
        }
        feed(0.01, ms: 500)    // background noise
        feed(0.2, ms: 300)     // speech
        feed(0.01, ms: 200)    // short pause (< hangover) — still speaking
        #expect(events == [.speechStarted])
        feed(0.2, ms: 200)
        feed(0.01, ms: 800)    // long silence → ended
        #expect(events == [.speechStarted, .speechEnded])
    }
}

/// Helpers to drive the simulator through its public, policy-gated path.
enum AuthorizedActionFixture {
    static let authority = CancellationAuthority()
    static let gate: ExecutionGate = {
        let g = authority.grant()
        return ExecutionGate(authority: authority, generation: g)
    }()
    static func open(_ app: String) -> AuthorizedAction {
        AuthorizedAction(proposal: ActionProposal(sessionID: UUID(), taskID: UUID(), generation: 1, observationVersion: 0,
                                                  kind: .activateApp(app), target: .none, targetApp: nil,
                                                  source: .deterministic(rule: "test")),
                         risk: .low, confirmedByUser: false)
    }
}
