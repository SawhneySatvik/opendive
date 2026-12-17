import OpenDiveCore

/// Fresh language on development fixtures. Only the instruction and experiment
/// ID change. Goal checks, forbidden effects and the six-step limit stay intact.
enum ParaphraseBench {
    static func scenarios(seed: UInt32) -> [SimScenario] {
        let instructions = [
            "transit.swap": "I need to go back the other way. Swap the endpoints without changing when I leave.",
            "ledger.series": "Fill the next pair of blank cells by carrying on the number pattern.",
            "mixroom.tempo": "Use twice the BPM shown here for the tempo, then synchronize.",
            "market.shipping": "Compare delivery methods with Ground first and Air second. Stop before ordering.",
            "agenda.zone": "Leave my home city as London. Turn on another clock for Tokyo.",
            "gallery.crop": "Make a square crop, center it on the subject, and apply it."
        ]
        return WorkflowSuite.scenarios(.development, seed: seed).compactMap { task in
            guard let text = instructions[task.id] else { return nil }
            var copy = task
            copy.id += "-reworded"
            copy.instruction = text
            return copy
        }
    }
}
