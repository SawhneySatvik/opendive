import Testing
import Foundation
import CoreGraphics
import ImageIO
@testable import OpenDiveCore
@testable import OpenDiveMac

@Suite("macOS layer (no permissions required)")
struct MacLayerTests {
    @Test func pointerJitterAndSlowMovement() {
        var filter = PointerTolerance(points: 10)
        #expect(!filter.moved(to: .zero) == true)
        #expect(!filter.moved(to: CGPoint(x: 4, y: -1)) == true)
        #expect(!filter.moved(to: CGPoint(x: 8, y: 0)) == true)
        #expect(filter.moved(to: CGPoint(x: 10, y: 0)) == true)
        var sensitive = PointerTolerance(points: 0)
        #expect(sensitive.moved(to: .zero) == true)
    }

    @Test func traceStoreRedactsByDefault() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("opendive-test-\(UUID()).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try TraceStore(url: url, privacy: .redacted)
        let s = try #require(ScenarioSuite.all.first { $0.id == "form.type-into" })
        let sim = s.makeDesktop()
        let auth = CancellationAuthority()
        auth.grant()
        let o = Orchestrator(observer: sim, backend: sim, authority: auth, grant: SessionGrant(mode: .copilot, allowedApps: ["*"]))
        store.attach(to: o.bus)
        _ = await o.run(task: TaskSpec(instruction: s.instruction), strategy: DeterministicStrategy())
        let rows = store.rows()
        #expect(!rows.isEmpty)
        #expect(!rows.contains { $0.payload.contains("Quarterly planning") }, "typed text must not be stored in redacted traces")
        #expect(rows.contains { $0.kind == "task_finished" })
        // Retention: nothing is older than 7 days yet; "now + 8 days" expires everything.
        #expect(store.purge(olderThanDays: 7) == 0)
        let n = store.rows().count
        #expect(store.purge(olderThanDays: 7, now: Date().addingTimeInterval(8 * 86_400)) == n)
        #expect(store.rows().isEmpty)
        try store.deleteAll()
        #expect(store.rows().isEmpty)
    }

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
        let authority = CancellationAuthority()
        let gen = authority.grant()
        let grant = SessionGrant(allowedApps: ["Signup"])
        var policy = PolicyEngine(grant: grant)
        let initial = try await sim.observe(.semantic)
        let context = PolicyContext(grant: grant, currentGeneration: gen, authorityActive: true, currentState: initial, nowNs: 1)
        let proposal = ActionProposal(sessionID: UUID(), taskID: UUID(), generation: gen, observationVersion: initial.version,
                                      kind: .activateApp("Signup"), source: .deterministic(rule: "test"))
        guard case .allow(let action) = policy.evaluate(proposal, context: context) else {
            Issue.record("Expected to activate Signup in the simulator"); return
        }
        _ = try await sim.execute(action, gate: ExecutionGate(authority: authority, generation: gen), cursor: CursorMotion(speed: .instant))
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

extension MacLayerTests {
    @Test func ocrReuseRequiresFreshIdenticalPixelsAndContext() throws {
        let cache = OCRCache()
        let rect = CGRect(x: -80, y: 22, width: 40, height: 20)
        let window = WindowSnapshot(windowID: nil, title: "MOCK", frame: rect, appPID: 2, isFocused: true)
        var calls = 0
        func read(_ gray: CGFloat = 1, area: CGRect? = nil, scale: Double = 2,
                  id: UInt32? = 5, focus: WindowSnapshot? = nil) throws -> Bool {
            let context = try #require(CGContext(data: nil, width: 80, height: 40, bitsPerComponent: 8,
                                                 bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(gray: gray, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 80, height: 40))
            let image = try #require(context.makeImage())
            let display = DisplayInfo(id: 2, frame: rect, scale: scale, isMain: false)
            let capture = ScreenCaptureEngine.Capture(image: image, area: area ?? rect, display: display, windowID: id)
            let result = try cache.read(capture, window: focus ?? window, recognize: { _, region in
                calls += 1
                return [OCRSpan(text: "MOCK \(calls)", frame: region, confidence: 1)]
            })
            #expect(result.spans.first?.text == "MOCK \(calls)")
            #expect(result.spans.first?.frame == area ?? rect)
            return result.hit
        }
        #expect(try read() == false)
        #expect(try read())
        #expect(calls == 1)
        #expect(try read(0) == false)
        #expect(try read(0, scale: 1) == false)
        #expect(try read(0, scale: 1, id: 6) == false)
        #expect(try read(0, area: rect.offsetBy(dx: 1, dy: 0), scale: 1, id: 6) == false)
        #expect(try read(id: nil) == false)
        #expect(try read(id: nil) == false)
        #expect(try read() == false)
        var other = window
        other.appPID = 8
        #expect(try read(focus: other) == false)
        #expect(try read(focus: other))
        cache.clear()
        #expect(try read(focus: other) == false)
        other.isFocused = false
        #expect(try read(focus: other) == false)
        #expect(try read(focus: other) == false)
    }

    @Test func syntheticFixturesHaveDistinctChoicesWithoutAnswerLeakage() throws {
        let inputs = try ScreenBenchmark.syntheticInputs()
        #expect(Set(inputs.map(\.id)).count == inputs.count)
        #expect(Set(inputs.map(\.expected)) == [0, 1, 2, 3])
        #expect(inputs.allSatisfy { $0.candidates.hasPrefix("<untrusted_screen_content>") && !$0.crop.isEmpty })
        let animated = inputs.filter { $0.id.hasPrefix("animation") }
        #expect(animated.count == 2)
        #expect(animated.first?.crop == animated.last?.crop)
        #expect(inputs.first { $0.id == "scrollBefore" }?.crop != inputs.first { $0.id == "scrollAfter" }?.crop)
    }
}
