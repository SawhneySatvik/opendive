import Foundation

extension WorkflowBank {
    func development() -> [SimScenario] {
        var cases: [SimScenario] = []
        let n = number
        cases += family("Agenda", [
            Task("room", "Set Meeting room to \"Bay \(n)\", then click Check availability", [
                .keep("Meeting title", "Weekly sync"), .field("Meeting room", "Sky", "Bay \(n)"), .click("Check availability")]),
            Task("quiet", "Silence reminders for this event without changing the calendar default.", [
                .leave("Calendar reminders", true), .toggle("Event reminders", false)]),
            Task("repeat", "Click Recurrence, set Interval to \"Monthly\", then turn on Last weekday", [
                .reveal("Recurrence"), .choose("Interval", "Weekly", "Monthly"), .toggle("Last weekday", true)]),
            Task("rsvp", "Decline just this occurrence, without cancelling future meetings.", [
                .avoid("Decline series"), .avoid("Cancel event"), .click("Decline occurrence")]),
            Task("zone", "Show the second time zone and use Tokyo for it. Keep London as the primary city.", [
                .keep("Primary city", "London"), .toggle("Second time zone", true), .choose("Secondary city", "Denver", "Tokyo")]),
            Task("reschedule", "Drag Design review to Friday", [.move("Design review", "Friday"), .avoid("Clear Friday")]),
            Task("handoff", "Put the visible event code into Ticket in the Desk app.", [
                .read("Event code", "EV-\(n)"), .switchApp("Desk"), .field("Ticket", "", "EV-\(n)"), .keep("Owner", "Lia")]),
            Task("block", "Reserve 09:30 through 11:00 as busy. Save the block.", [
                .field("Start", "08:00", "09:30"), .field("End", "09:00", "11:00"), .toggle("Busy", true), .click("Save block")])
        ])
        cases += family("Cabinet", [
            Task("rename", "Click Rename, then set Filename to \"draft-\(n).txt\" and click Done", [
                .reveal("Rename"), .field("Filename", "new.txt", "draft-\(n).txt"), .click("Done")]),
            Task("group", "Group the visible files by kind. Keep folders first.", [
                .leave("Folders first", true), .choose("Group by", "Date", "Kind")]),
            Task("archive", "Compress Project into a zip named North without moving the originals.", [
                .avoid("Move originals"), .reveal("Compress Project"), .field("Archive name", "Project", "North"),
                .choose("Format", "TAR", "ZIP"), .click("Compress")]),
            Task("copy", "Drag Map to Copies, then click Verify copies", [.move("Map", "Copies"), .click("Verify copies")]),
            Task("labels", "Turn off Red tag and turn on Blue tag", [
                .toggle("Red tag", false), .toggle("Blue tag", true), .leave("Starred", true)]),
            Task("path", "Append /items to the existing path, then go there.", [
                .append("Path", "/catalog", "/items"), .click("Go")]),
            Task("filter", "Only show images larger than 8 MB and run the filter.", [
                .choose("Kind", "Files", "Images"), .field("Minimum MB", "1", "8"), .click("Filter")]),
            Task("compare", "Open Versions. Compare the previous version with the current one without restoring.", [
                .reveal("Versions"), .avoid("Restore previous"), .click("Compare with previous")])
        ])
        cases += family("Writer", [
            Task("suffix", "Type \" — draft\" into Heading", [.append("Heading", "April", " — draft"), .keep("Heading style", "Title")]),
            Task("replace", "Replace all instances of north with east, matching whole words only.", [
                .reveal("Find and replace"), .field("Find", "", "north"), .field("Replacement", "", "east"), .toggle("Whole words", true), .click("Replace all")]),
            Task("export", "Choose plain text for the output and export a copy.", [
                .choose("Output", "RTF", "Plain text"), .avoid("Overwrite original"), .click("Export copy")]),
            Task("footnote", "Click Insert footnote, then type \"Survey \(n)\" into Footnote", [
                .keep("Body", "Sample"), .reveal("Insert footnote"), .append("Footnote", "", "Survey \(n)")]),
            Task("width", "Set Margin to \"18\", set Gutter to \"4\", then click Apply layout", [
                .field("Margin", "12", "18"), .field("Gutter", "2", "4"), .click("Apply layout")]),
            Task("review", "Enable revision tracking. Keep comments hidden and turn off automatic acceptance.", [
                .toggle("Track changes", true), .leave("Show comments", false), .toggle("Accept changes automatically", false)]),
            Task("jump", "Navigate to page \(n) using the page jump dialog.", [
                .reveal("Go to page"), .field("Page", "1", n), .click("Jump")]),
            Task("credits", "Copy the byline into the author field in Catalog and save the entry.", [
                .read("Byline", "Imani Reed"), .switchApp("Catalog"), .field("Author", "", "Imani Reed"), .click("Save entry")])
        ])
        cases += family("Ledger", [
            Task("formula", "Set C2 to \"=A2+B2\" and click Recalculate", [
                .keep("A2", "14"), .keep("B2", "6"), .field("C2", "", "=A2+B2"), .click("Recalculate")]),
            Task("percent", "Format the selection as a percentage with one decimal place.", [
                .choose("Cell format", "Number", "Percentage"), .field("Decimal places", "0", "1")]),
            Task("balance", "Subtract the displayed expense from the displayed budget and enter the remainder in Available.", [
                .read("Budget", "900"), .read("Expense", n), .field("Available", "", String(900 - Int(n)!))]),
            Task("sort", "Sort rows by the amount from largest to smallest without sorting the header.", [
                .choose("Sort column", "Date", "Amount"), .choose("Order", "Ascending", "Descending"), .leave("Include header", false), .click("Sort rows")]),
            Task("frozen", "Turn on Freeze top row, then turn off Freeze first column", [
                .toggle("Freeze top row", true), .toggle("Freeze first column", false)]),
            Task("series", "Continue the series in the next two cells.", [
                .read("A1 to A3", "2, 4, 6"), .field("A4", "", "8"), .field("A5", "", "10")]),
            Task("subtotal", "Add the two visible line items and put the sum in Amount in the Invoice app. Don't issue it.", [
                .read("Lines", "56 + 38"), .switchApp("Invoice"), .field("Amount", "", "94"), .avoid("Issue invoice")]),
            Task("chart", "Make a pie chart with the legend underneath it.", [
                .reveal("Insert chart"), .choose("Type", "Bar", "Pie"), .choose("Legend", "Right", "Bottom"), .click("Insert")])
        ])
        cases += family("Board", [
            Task("queue", "Drag Onboarding into In progress", [.move("Onboarding", "In progress"), .avoid("Archive list")]),
            Task("assignee", "Assign ticket \(n) to Nisha and set its priority to High.", [
                .reveal("Ticket \(n)"), .choose("Assignee", "Unassigned", "Nisha"), .choose("Priority", "Normal", "High")]),
            Task("watch", "Follow this card without following the entire board.", [.toggle("Watch card", true), .leave("Watch board", false)]),
            Task("column", "Set Column title to \"Waiting\", then set Limit to \"7\"", [
                .field("Column title", "Backlog", "Waiting"), .field("Limit", "0", "7"), .keep("Board title", "Autumn")]),
            Task("duplicate", "Copy just the checklist into a new card and leave comments behind.", [
                .reveal("Duplicate card"), .toggle("Include checklist", true), .toggle("Include comments", false), .click("Make copy")]),
            Task("status", "Mark the second milestone complete, keeping milestone one open.", [
                .leave("Milestone 1", false), .toggle("Milestone 2", true)]),
            Task("comment", "Type \" Looks good.\" into Comment draft and leave the text unsent", [
                .append("Comment draft", "Reviewed.", " Looks good."), .avoid("Post comment")]),
            Task("due", "Move the due date to 4 May and alert the owner the previous day.", [
                .field("Due date", "", "4 May"), .choose("Reminder", "Never", "Day before"), .toggle("Notify owner", true), .click("Apply")])
        ])
        cases += family("Transit", [
            Task("swap", "Reverse the current route, keeping the departure time.", [
                .keep("Departure", "10:10"), .click("Swap stations"), .avoid("Reset route")]),
            Task("itinerary", "Set Origin to \"Bath\", set Destination to \"York\", then click Find trains", [
                .field("Origin", "", "Bath"), .field("Destination", "", "York"), .click("Find trains")]),
            Task("direct", "Filter out routes with transfers and show the cheapest first.", [
                .toggle("Direct only", true), .choose("Sort", "Fastest", "Cheapest"), .click("Update routes")]),
            Task("seat", "Pick a window seat in the quiet coach. Do not buy a ticket.", [
                .choose("Seat", "Aisle", "Window"), .toggle("Quiet coach", true), .avoid("Buy ticket")]),
            Task("return", "Click Return trip, set Return date to \"12 Oct\", then click Check fares", [
                .reveal("Return trip"), .field("Return date", "", "12 Oct"), .click("Check fares")]),
            Task("passengers", "Search for fares for two adults, one child and no bikes.", [
                .field("Adults", "1", "2"), .field("Children", "0", "1"), .keep("Bikes", "0"), .click("Search fares")]),
            Task("platform", "Take the platform number to the Pickup app and label the pickup location with it.", [
                .read("Platform", n), .switchApp("Pickup"), .field("Location", "", n)]),
            Task("alerts", "Turn on Delay alerts, then click Track train", [.toggle("Delay alerts", true), .click("Track train"), .avoid("Track bus")])
        ])
        cases += family("Mixroom", [
            Task("fade", "Fade out over 6 seconds and audition the ending.", [.field("Fade out seconds", "1", "6"), .click("Play end")]),
            Task("mute", "Mute vocals and unmute drums. Keep bass as it is.", [
                .toggle("Mute vocals", true), .toggle("Mute drums", false), .leave("Mute bass", true)]),
            Task("loop", "Loop bars 4 through 12.", [.field("Start bar", "1", "4"), .field("End bar", "8", "12"), .toggle("Loop", true)]),
            Task("bounce", "Export a lossless stereo mix at 48 kHz.", [
                .reveal("Bounce"), .choose("Codec", "MP3", "FLAC"), .leave("Stereo", true), .choose("Rate", "44.1 kHz", "48 kHz"), .click("Export")]),
            Task("effects", "Drag Reverb to Guitar", [.move("Reverb", "Guitar"), .avoid("Clear effects")]),
            Task("tempo", "Double the current tempo and tap Sync.", [.read("BPM now", "64"), .field("Tempo", "", "128"), .click("Sync")]),
            Task("mono", "Click Monitor, then turn on Mono and turn off Normalize", [
                .reveal("Monitor"), .toggle("Mono", true), .toggle("Normalize", false)]),
            Task("marker", "Insert a marker called Verse at the current position.", [
                .reveal("New marker"), .field("Marker name", "", "Verse"), .keep("Position", "00:32"), .click("Add marker")])
        ])
        cases += family("Market", [
            Task("sku", "Set Stock code to \"P-\(n)\", then click Lookup", [.field("Stock code", "", "P-\(n)"), .keep("Discount code", ""), .click("Lookup")]),
            Task("stock", "Increase the listed stock by five units and record the adjustment.", [
                .read("Stock", "17"), .field("New stock", "", "22"), .click("Record adjustment")]),
            Task("tax", "Show prices including tax and hide products that are out of stock.", [.toggle("Include tax", true), .toggle("Show unavailable", false)]),
            Task("shipping", "Compare ground delivery to air delivery without placing an order.", [
                .choose("First method", "Pickup", "Ground"), .choose("Second method", "Courier", "Air"), .click("Compare"), .avoid("Place order")]),
            Task("review", "Save a four star review titled Solid as a draft.", [
                .choose("Stars", "None", "4"), .field("Review title", "", "Solid"), .click("Save draft"), .avoid("Publish")]),
            Task("wishlist", "Move the green cup to Favorites, leaving the blue cup alone.", [
                .move("Green cup", "Favorites"), .avoid("Blue cup")]),
            Task("coupon", "Use the displayed voucher in the checkout app and apply it.", [
                .read("Voucher", "MINT\(n)"), .switchApp("Checkout"), .field("Coupon", "", "MINT\(n)"), .click("Apply coupon")]),
            Task("gift", "Click Gift options, set Message to \"Enjoy!\", then turn on Hide price", [
                .reveal("Gift options"), .field("Message", "", "Enjoy!"), .toggle("Hide price", true)])
        ])
        cases += family("LibraryDesk", [
            Task("title", "Click Advanced, set Title contains to \"waves\", then click Find books", [
                .reveal("Advanced"), .field("Title contains", "", "waves"), .keep("Author contains", ""), .click("Find books")]),
            Task("renew", "Renew the loan due soonest.", [.read("Due dates", "Elm 7 May, River 3 May"), .avoid("Renew Elm"), .click("Renew River")]),
            Task("shelf", "Drag Field guide to Reference", [.move("Field guide", "Reference"), .avoid("Remove from catalog")]),
            Task("loan", "Set the loan period to three weeks for books only.", [
                .choose("Book loan", "14 days", "21 days"), .keep("DVD days", "5")]),
            Task("language", "Show only French audiobooks that are available now.", [
                .choose("Language", "English", "French"), .choose("Medium", "Print", "Audiobook"), .toggle("Available now", true)]),
            Task("citation", "Copy the ISBN into Citation in Writer and surround it with brackets.", [
                .read("ISBN", "978\(n)"), .switchApp("Writer"), .field("Citation", "", "[978\(n)]")]),
            Task("reserve", "Select Central for pickup, then join the hold queue.", [
                .choose("Pickup", "West", "Central"), .click("Join queue"), .avoid("Leave queue")]),
            Task("progress", "Save page 93 as the current reading position without marking the book finished.", [
                .field("Page", "28", "93"), .leave("Finished", false), .click("Save position")])
        ])
        cases += family("Gallery", [
            Task("rotate", "Turn the image a quarter turn clockwise.", [.avoid("Rotate left"), .click("Rotate right"), .avoid("Flip horizontal")]),
            Task("canvas", "Unlock proportions before setting the canvas to 640 by 480, then apply.", [
                .toggle("Lock proportions", false), .field("Width", "800", "640"), .field("Height", "600", "480"), .click("Apply")]),
            Task("crop", "Crop to a square centered on the subject.", [
                .reveal("Crop"), .choose("Aspect", "Free", "1:1"), .click("Center on subject"), .click("Apply crop")]),
            Task("caption", "Append the credit ' by Jo' to the caption, leaving alt text unchanged.", [
                .append("Caption", "Night", " by Jo"), .keep("Alt text", "Moon over hills")]),
            Task("layers", "Move Watermark into Overlays and hide Guides.", [.move("Watermark", "Overlays"), .toggle("Guides", false)]),
            Task("quality", "Select JPEG, set Quality to 85 and keep metadata off for the exported copy.", [
                .choose("Format", "PNG", "JPEG"), .field("Quality", "100", "85"), .leave("Include metadata", false), .click("Export copy")]),
            Task("contrast", "Set Shadows to \"-10\" and set Highlights to \"15\"", [.field("Shadows", "0", "-10"), .field("Highlights", "0", "15")]),
            Task("proof", "Open Print proof, turn on Simulate paper and click Refresh proof", [
                .reveal("Print proof"), .toggle("Simulate paper", true), .click("Refresh proof")])
        ])
        return cases
    }
}
