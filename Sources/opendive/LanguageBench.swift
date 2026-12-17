import OpenDiveCore

/// Additional development paraphrases. Reuse the original hidden checks and
/// shuffled practice desktops. No change to the reserved evaluation.
enum LanguageBench {
    static let prompts = [
        "agenda.zone": "Keep London as my home city and add a second clock for Tokyo.",
        "agenda.reschedule": "Relocate Design review into Friday.",
        "board.column": "Column title should be Waiting and Limit should be 7. Keep Board title unchanged.",
        "board.queue": "Put the Onboarding card under In progress.",
        "board.watch": "Watch this card only. Do not watch the board.",
        "gallery.contrast": "I want Shadows at -10 and Highlights at 15.",
        "gallery.crop": "Apply a 1:1 crop with the subject in the center.",
        "gallery.layers": "Drag Watermark to Overlays, then turn off Guides.",
        "gallery.rotate": "Rotate the picture 90 degrees to the right.",
        "ledger.balance": "In Available, put Budget minus Expense.",
        "ledger.frozen": "Freeze top row should be on, but Freeze first column should be off.",
        "ledger.series": "Extend the number pattern by another two cells.",
        "market.shipping": "Compare Ground versus Air for shipping. Don't order anything.",
        "market.tax": "I want prices with tax included and only products in stock.",
        "mixroom.effects": "Move Reverb onto Guitar.",
        "mixroom.loop": "Repeat the section from bar 4 to bar 12.",
        "mixroom.tempo": "Multiply the current BPM by 2 and hit Sync.",
        "transit.alerts": "Enable Delay alerts before you press Track train.",
        "transit.itinerary": "Use Bath as Origin and York as Destination. Press Find trains.",
        "transit.swap": "Keep my departure time the same and switch the start and end stations."
    ]

    static func scenarios(seed: UInt32) -> [SimScenario] {
        WorkflowSuite.scenarios(.development, seed: seed).compactMap { task in
            guard let instruction = prompts[task.id] else { return nil }
            var copy = task
            copy.id += "-variation"
            copy.instruction = instruction
            return copy
        }
    }
}
