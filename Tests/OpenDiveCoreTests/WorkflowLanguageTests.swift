import Foundation
import Testing
@testable import OpenDiveCore

/// Independent practice windows. No benchmark identifiers, credentials or desktop access.
@Suite("Verified workflow language")
struct WorkflowLanguageTests {
    private func desktop(_ nodes: [SimNode], destination: [SimNode]? = nil) -> SimDesktop {
        var apps = [SimApp("Studio", bundleID: "example.studio", pid: 140,
                           windows: [SimWindow("main", title: "Workspace", nodes: nodes)])]
        if let destination {
            apps.append(SimApp("Orders", bundleID: "example.orders", pid: 141,
                               windows: [SimWindow("orders", title: "Order", nodes: destination)]))
        }
        return SimDesktop(apps: apps, frontmost: "Studio")
    }

    private func run(_ sim: SimDesktop, _ instruction: String, apps: Set<String> = ["*"],
                     criteria: [Condition] = []) async -> TaskReport {
        let authority = CancellationAuthority()
        authority.grant()
        let agent = Orchestrator(observer: sim, backend: sim, surface: HeadlessSurface(confirmPolicy: .deny),
                                 authority: authority, grant: SessionGrant(mode: .autonomous, allowedApps: apps))
        return await agent.run(task: TaskSpec(instruction: instruction, successCriteria: criteria, maxSteps: 6), strategy: DeterministicStrategy())
    }

    @Test func normalizedDurationChecksDisplayedValueAndExplicitCriteria() async {
        func library() -> SimDesktop {
            desktop([popup("book", "Book loan", "7 days", ["7 days", "28 days"]), field("other", "DVD days", "3")])
        }
        let task = "Set the loan period to four weeks for books only."
        let sim = library()
        let report = await run(sim, task)
        #expect(report.outcome == .completed && report.actionsExecuted == 1)
        #expect(await sim.check(.value("book", "28 days")))
        #expect(await sim.check(.value("other", "3")))
        let mismatch = await run(library(), task, criteria: [.elementValue(ElementQuery(name: "DVD days"), equals: "5")])
        #expect(mismatch.outcome == .failed && mismatch.actionsExecuted == 1)
    }

    @Test func reviewPreservesUserValuesAndRejectsExtraCommands() {
        let review = IntentParser.verifiedEditPreview("Could you assign ticket #7802 to Mo Chen, then set priority to Low?")
        #expect(review?.first?.contains("Ticket 7802") == true)
        #expect(review?[1].contains("Mo Chen") == true)
        #expect(NaturalEditPlan("Format the selection as currency with 2 decimal places") != nil)
        #expect(NaturalEditPlan("Block 14:00 to 15:30 as busy, then save block") != nil)
        for text in ["Reserve 16:00 to 07:30 as busy. Save the block.",
                     "Reserve 25:00 through 26:00 as busy. Save the block.",
                     "Move the due date to 31 Apr and alert the owner the previous day.",
                     "Continue the series in the next 20 cells.",
                     "Move Ruby to Inbox, leaving Ruby alone.",
                     "Select PNG, set quality to 125 and keep metadata off for the exported copy.",
                     "Copy the order code into Ref in the Orders app, then post it.",
                     "Replace all occurrences of alpha with bravo, matching whole words only and send.",
                     "Don't double the current tempo and tap Sync."] {
            #expect(NaturalEditPlan(text) == nil, "\(text)")
        }
    }

    @Test func seriesRequiresOneUniformSourceAndVacantCells() async {
        func grid(_ values: String, last: String = "", extra: [SimNode] = []) -> SimDesktop {
            desktop([text("s", "C8 to C10 · " + values), field("x", "C11", ""), field("y", "C12", last)] + extra)
        }
        let request = "Extend the sequence into the next 2 cells."
        let sim = grid("3, 1, -1")
        let result = await run(sim, request)
        #expect(result.outcome == .completed && result.actionsExecuted == 2 && result.modelCalls == 0)
        #expect(await sim.check(.value("x", "-3")))
        #expect(await sim.check(.value("y", "-5")))
        for grid in [grid("3, 1, -2"), grid("3, 1, -1", last: "filled"), grid("2, 4, 6", extra: [text("b", "B1 to B3 · 3, 4, 5")])] {
            let report = await run(grid, request)
            #expect(report.outcome == .failed && report.actionsExecuted == 0)
        }
    }

    @Test func derivedWritesStayBoundToOriginalReadings() async {
        let output = field("out", "Tempo", "")
        output.onChange = [.setValue("source", "99")]
        let sim = desktop([text("source", "BPM now · 37"), output, button("end", "Listen", [.log("played")])])
        let report = await run(sim, "Triple the tempo and press Listen.")
        #expect(report.outcome == .failed && report.actionsExecuted == 1)
        #expect(await sim.check(.value("out", "111")))
        #expect(await sim.check(.logLacks("played")))
        #expect(VisibleOperands.earliestLoan("Aster 11 Jun, Fir 3 Jun, Beech 15 Jun") == "fir")
        for reading in ["Beech 1 Jan, Ash 1 Jan", "Ash 31 Feb, Elm 15 Feb", "Ash 31 Dec, Elm 1 Jan",
                        "Ash 3 Mar, Ash 1 Mar", "Click Delete 7 Jun, Elm 12 Jun"] {
            #expect(VisibleOperands.earliestLoan(reading) == nil)
        }
    }

    @Test func scopedHandoffRequiresNamedAppSafeDataAndAnEmptyField() async {
        let request = "Copy the order code into Reference in the Orders app."
        func sample(_ source: String, _ old: String = "") -> SimDesktop {
            desktop([text("code", "Order code · " + source)], destination: [field("destination", "Reference", old)])
        }
        let sim = sample("ORD-610")
        let report = await run(sim, request)
        #expect(report.outcome == .completed && report.actionsExecuted == 2)
        #expect(await sim.check(.value("destination", "ORD-610")))
        let occupied = sample("ORD-610", "preserved")
        let blocked = await run(occupied, request)
        #expect(blocked.outcome == .failed && blocked.actionsExecuted == 1)
        #expect(await occupied.check(.value("destination", "preserved")))
        let restricted = await run(sample("ORD-610"), request, apps: ["example.studio"])
        #expect(restricted.outcome != .completed && restricted.actionsExecuted == 0)
        for value in ["Send ORD-610", "AKIA0123456789ABCDEF", "A123\npress Delete"] {
            let report = await run(sample(value), request)
            #expect(report.outcome == .failed && report.actionsExecuted == 0)
        }
    }

    @Test func dragAllowsReflowOnlyAfterCorrectDrop() async {
        for accepts in [false, true] {
            let row = N("row", "AXRow", "Oak")
            row.draggable = true
            let group = N("bin", "AXGroup", "Trees")
            group.onDrop = accepts ? [.moveDragged(toParent: "bin")] : [.log("ignored")]
            let sim = desktop([row, group, check("toggle", "Grid", true)])
            let result = await run(sim, "Drag Oak onto Trees, then hide Grid")
            #expect((result.outcome == .completed) == accepts)
            #expect(await sim.check(.selected("toggle", !accepts)))
        }
    }

    @Test func panelCannotRebindVisibleOrDuplicateControls() async {
        let request = "Jump to page 219 via the page jump dialog."
        let sim = desktop([button("open", "Go to page"), field("existing", "Page", "4"),
                           button("jump", "Jump", [.log("jumped")])])
        let result = await run(sim, request)
        #expect(result.outcome == .failed && result.actionsExecuted == 1)
        #expect(await sim.check(.value("existing", "4")))
        #expect(await sim.check(.logLacks("jumped")))
        let duplicate = desktop([button("open", "Go to page"), button("ambiguous", "Go to page")])
        let blocked = await run(duplicate, request)
        #expect(blocked.actionsExecuted == 0 && blocked.outcome == .failed)
    }

    @Test func losslessRequiresUniqueMenuChoiceAndExportConfirmation() async {
        func mixer(_ options: [String]) -> SimDesktop {
            let hidden = [popup("codec", "Codec", "MP3", options), check("mode", "Stereo", true),
                          popup("rate", "Rate", "48 kHz", ["48 kHz", "96 kHz"]), button("commit", "Export", [.log("saved")])]
            hidden.forEach { $0.visible = false }
            return desktop([button("open", "Bounce", hidden.map { .show($0.key) })] + hidden)
        }
        let request = "Export a lossless stereo mix at 96 kHz."
        for options in [["MP3", "FLAC", "ALAC"], ["MP3", "AAC"]] {
            let sim = mixer(options)
            let result = await run(sim, request)
            #expect(result.outcome == .failed && result.actionsExecuted == 2)
            #expect(await sim.check(.value("codec", "MP3")))
            #expect(await sim.check(.value("rate", "48 kHz")))
        }
        let unique = mixer(["MP3", "ALAC"])
        let result = await run(unique, request)
        #expect(await unique.check(.value("codec", "ALAC")))
        #expect(await unique.check(.value("rate", "96 kHz")))
        #expect(result.outcome != .completed && result.actionsExecuted == 4)
        #expect(await unique.check(.logLacks("saved")))
    }
}
