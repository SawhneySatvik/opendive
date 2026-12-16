import Foundation

// Evaluation only. Do not use these scenarios for training, model selection or
// prompt tuning. Reserve whole applications, including their task instructions.
extension WorkflowBank {
    func reserved() -> [SimScenario] {
        let n = number
        var cases: [SimScenario] = []
        cases += family("Dispatch", [
            Task("van", "Allocate the lightest van that can carry the consignment, then reserve its loading bay.", [
                .read("Load", "480 kg"), .read("Van limits", "Ash 450, Oak 550, Elm 900 kg"),
                .choose("Van", "None", "Oak"), .click("Reserve loading bay")]),
            Task("address", "Split the printed destination into town and postal code. Leave the origin alone.", [
                .read("Destination", "Dover, CT16"), .keep("Origin", "Rye"), .field("Town", "", "Dover"), .field("Postal code", "", "CT16")]),
            Task("scan", "Click Receive, enter the carton number with its prefix removed and mark it inspected.", [
                .read("Carton", "CRT-\(n)"), .reveal("Receive"), .field("Number", "", n), .toggle("Inspected", true)]),
            Task("return", "Reroute the damaged parcel into Returns, then file a damage note saying Torn.", [
                .move("Damaged parcel", "Returns"), .field("Damage note", "", "Torn"), .click("File note")]),
            Task("handover", "Combine route and stop as route/stop in the Gate app and request entry.", [
                .read("Route", "R\(n)"), .read("Stop", "04"), .switchApp("Gate"), .field("Reference", "", "R\(n)/04"), .click("Request entry")]),
            Task("labels", "Set Label count to \"3\", turn on Fragile and click Generate labels", [
                .field("Label count", "1", "3"), .toggle("Fragile", true), .leave("International", false), .click("Generate labels")]),
            Task("capacity", "Mark every full dock unavailable. Do not change the empty dock.", [
                .read("Occupancy", "Red full, Blue empty, Green full"), .toggle("Red available", false), .leave("Blue available", true), .toggle("Green available", false)]),
            Task("trace", "Use the newest checkpoint as the tracking location and refresh the estimate.", [
                .read("Checkpoints", "14:12 Hub, 13:54 Yard"), .field("Location", "Yard", "Hub"), .click("Refresh estimate")])
        ])
        cases += family("Conservatory", [
            Task("moisture", "Water only the beds below 20 percent moisture.", [
                .read("Moisture", "Fern 14%, Mint 20%, Sage 17%"), .click("Water Fern"), .avoid("Water Mint"), .click("Water Sage")]),
            Task("lighting", "Set the lighting cycle to start at 06:00 and stop twelve hours later.", [
                .reveal("Light cycle"), .field("Lights on", "08:00", "06:00"), .field("Lights off", "20:00", "18:00")]),
            Task("divide", "Distribute 36 seedlings evenly across four trays and record the count per tray.", [
                .field("Per tray", "", "9"), .keep("Tray count", "4"), .click("Record count")]),
            Task("labels", "Use the genus alone as the short name on the tag in the Labeler app.", [
                .read("Botanical name", "Acer rubrum"), .switchApp("Labeler"), .field("Short name", "", "Acer"), .keep("Batch", n)]),
            Task("log", "Type \" / repotted\" into Care history, then turn off Needs repotting", [
                .append("Care history", "Pruned", " / repotted"), .toggle("Needs repotting", false)]),
            Task("move", "Separate the two seedlings into their matching zones.", [
                .read("Plan", "Lime to Warm, Pine to Cool"), .move("Lime", "Warm"), .move("Pine", "Cool")]),
            Task("threshold", "Set the humidity warning five points below the displayed target and enable it.", [
                .read("Target humidity", "65"), .field("Warning threshold", "50", "60"), .toggle("Humidity warning", true)]),
            Task("season", "Change to winter mode and disable outdoor watering, keeping frost alerts on.", [
                .choose("Season", "Summer", "Winter"), .toggle("Outdoor watering", false), .leave("Frost alerts", true)])
        ])
        cases += family("Museum", [
            Task("dates", "Copy the year from the inscription into the archive and select its century.", [
                .read("Inscription", "May 1847"), .switchApp("Archive"), .field("Year", "", "1847"), .choose("Century", "Unknown", "19th")]),
            Task("admit", "Issue the correct number of adult passes for a party of seven including two children.", [
                .field("Adults", "1", "5"), .field("Children", "0", "2"), .click("Issue passes")]),
            Task("light", "Turn off Spotlight and turn on Indirect light", [
                .toggle("Spotlight", false), .toggle("Indirect light", true), .leave("Exit light", true)]),
            Task("label", "Add the location in parentheses to the object's existing caption and save it.", [
                .read("Room", "Atrium"), .append("Caption", "Vessel", " (Atrium)"), .click("Save caption")]),
            Task("audit", "Flag the object whose recorded shelf differs from the observed shelf.", [
                .read("A", "North / North"), .read("B", "East / West"), .avoid("Flag A"), .click("Flag B")]),
            Task("tour", "Book the earliest tour that starts after 14:00 for a group of three.", [
                .read("Available tours", "13:30, 14:00, 14:15, 15:00"), .choose("Start", "13:30", "14:15"),
                .field("Group size", "1", "3"), .click("Book tour")]),
            Task("audio", "Choose the French guide, switch on subtitles and play the introduction.", [
                .reveal("Audio guide"), .choose("Narration", "English", "French"), .toggle("Subtitles", true), .click("Play introduction")]),
            Task("return", "Drag Loan \(n) to Outgoing and click Prepare return", [
                .move("Loan \(n)", "Outgoing"), .avoid("Cancel loan"), .click("Prepare return")])
        ])
        cases += family("Classroom", [
            Task("mean", "Enter the arithmetic mean of the three scores as a whole number and verify it.", [
                .read("Scores", "70, 80, 90"), .field("Mean", "", "80"), .click("Verify grade")]),
            Task("attendance", "Mark everyone present apart from the two names in the absence list.", [
                .read("Absent", "Tao, Nina"), .leave("Tao present", false), .toggle("Lee present", true), .leave("Nina present", false), .toggle("Max present", true)]),
            Task("feedback", "Start a private note for the last student alphabetically, enter Good progress, and leave it unpublished.", [
                .avoid("Select Ava"), .reveal("Select Zoya"), .field("Private note", "", "Good progress"), .avoid("Publish feedback")]),
            Task("assignment", "Set Assignment to \"Map \(n)\", click Rubric, set Points to \"12\", then click Save rubric", [
                .field("Assignment", "", "Map \(n)"), .reveal("Rubric"), .field("Points", "10", "12"), .click("Save rubric")]),
            Task("pair", "Create a team name from the initials of the partners in shown order.", [
                .read("Partners", "Sam + Jin"), .field("Team", "", "SJ"), .click("Create team")]),
            Task("schedule", "Transfer the exam date to Planner using DD/MM format.", [
                .read("Exam", "2027-05-12"), .switchApp("Planner"), .field("Day", "", "12/05")]),
            Task("anonymous", "Hide names during peer review, allow two reviews per essay and apply the policy.", [
                .toggle("Show names", false), .field("Reviews per essay", "1", "2"), .click("Apply policy")]),
            Task("resit", "Move the failed attempt to Retakes and append the reason to Notes after a colon.", [
                .read("Reason", "Absent"), .move("Failed attempt", "Retakes"), .append("Notes", "Resit", ": Absent")])
        ])
        cases += family("Stagecraft", [
            Task("cue", "Number the next cue using three digits. Keep its color and arm it.", [
                .read("Previous cue", "008"), .field("Cue", "", "009"), .keep("Color", "Gold"), .toggle("Armed", true)]),
            Task("sound", "Click Sound check, turn on Left speaker and turn off Right speaker", [
                .reveal("Sound check"), .toggle("Left speaker", true), .toggle("Right speaker", false)]),
            Task("costume", "Look up the costume code, reverse its two parts and enter it separated by a hyphen in Wardrobe.", [
                .read("Costume", "A/\(n)"), .switchApp("Wardrobe"), .field("Item code", "", "\(n)-A")]),
            Task("chairs", "Request enough extra chairs to seat everyone on the guest list.", [
                .read("Guests", "41"), .read("Chairs", "36"), .field("Extra", "", "5"), .click("Request chairs")]),
            Task("focus", "Bring up the center light at half power. Leave the wings dark.", [
                .leave("Wings", false), .field("Center percent", "0", "50"), .toggle("Center light", true)]),
            Task("playlist", "Move the interlude after Act One and choose a dissolve between them.", [
                .move("Interlude", "After Act One"), .choose("Transition", "Cut", "Dissolve")]),
            Task("delay", "Delay the countdown by a minute and a half in seconds, then test without starting the show.", [
                .field("Delay seconds", "0", "90"), .click("Test countdown"), .avoid("Start show")]),
            Task("scene", "Rename the opening scene to Harbor, switch its backdrop to Dusk and save a local copy.", [
                .field("Opening scene", "Prologue", "Harbor"), .choose("Backdrop", "Noon", "Dusk"), .click("Save local copy"), .avoid("Sync")])
        ])
        return cases
    }
}
