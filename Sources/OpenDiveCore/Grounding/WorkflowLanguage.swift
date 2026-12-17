import Foundation

extension NaturalEditPlan {
    /// A source can supply data, never an application, field name or next operation.
    struct Transfer: Sendable {
        enum Format: Sendable { case identifier, author, digits, citation, total }
        let source, app, field: String
        let format: Format
        var button: String?
        var preview: String {
            let verb = switch format {
            case .total: "Sum two amounts from"
            case .citation: "Copy and bracket"
            default: "Copy"
            }
            return "\(verb) \(source) into empty \(app) → \(field)" + (button.map { ", then press \($0)" } ?? "")
        }

        func render(_ input: String) -> String? {
            func matches(_ pattern: String) -> Bool { IntentParser.match(input, pattern) != nil }
            switch format {
            case .identifier: return matches(#"^(?=[a-z0-9_-]*[0-9])[a-z0-9_-]{2,32}$"#) ? input : nil
            case .author: return matches(#"^\p{L}[\p{L}'-]*(?: \p{L}[\p{L}'-]*){0,3}$"#) ? input : nil
            case .digits: return matches(#"^[0-9]{1,9}$"#) ? input : nil
            case .citation: return matches(#"^[0-9]{5,13}$"#) ? "[\(input)]" : nil
            case .total:
                guard let m = IntentParser.match(input, #"^([0-9]{1,9}) *\+ *([0-9]{1,9})$"#),
                      let x = Int(m[1]), let y = Int(m[2]) else { return nil }
                return String(x + y)
            }
        }
    }

    static func count(_ word: String) -> Int? {
        let words = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]
        return words.firstIndex(of: word.lowercased()) ?? Int(word)
    }

    /// Use whole clauses. Captured values preserve user casing. Optional endings
    /// below only allow the stated restriction, never a second arbitrary command.
    private static let label = #"([a-z][\w-]*(?: (?!or |if |and |then |but |except |unless |without |instead )[a-z][\w-]*){0,2}?)"#
    private static let quantity = #"([a-z]+|[0-9]{1,3})"#
    private static let then = #"(?:,? (?:and |then )|\. )"#

    static func workflow(_ text: String) -> [Edit]? {
        func match(_ pattern: String) -> [String]? { IntentParser.match(text, "^" + pattern + "$") }
        let tap = #"(?:tap|press|click)"#
        if let m = match(#"(?:put|copy|enter) (?:the )?(?:visible |displayed )?((?:event|booking|order|product) code) (?:in|into) "# + label + #" in (?:the )?([a-z][\w-]*) app"#) {
            return [.transfer(.init(source: m[1], app: m[3], field: m[2], format: .identifier))]
        }
        if let m = match(#"copy (?:the )?byline into (?:the )?author field in ([a-z][\w-]*)"# + then + #"save (?:the )?entry"#) {
            return [.transfer(.init(source: "Byline", app: m[1], field: "Author", format: .author, button: "Save entry"))]
        }
        if let m = match(#"(?:sum|add) (?:the )?two (?:visible |displayed )?line items"# + then +
                         #"(?:enter|put) (?:the )?(?:total|sum) in "# + label + #" in (?:the )?([a-z][\w-]*) app(?:\. (?:don't|do not) issue it| without issuing it)?"#) {
            return [.transfer(.init(source: "Lines", app: m[2], field: m[1], format: .total))]
        }
        if let m = match(#"(?:take|copy) (?:the )?platform number to (?:the )?([a-z][\w-]*) app"# + then + #"label (?:the )?pickup location with it"#) {
            return [.transfer(.init(source: "Platform", app: m[1], field: "Location", format: .digits))]
        }
        if let m = match(#"(?:use|copy) (?:the )?(?:displayed|visible) voucher in (?:the )?([a-z][\w-]*) app"# + then + #"apply it"#) {
            return [.transfer(.init(source: "Voucher", app: m[1], field: "Coupon", format: .identifier, button: "Apply coupon"))]
        }
        if let m = match(#"copy (?:the )?isbn into "# + label + #" in ([a-z][\w-]*)"# + then + #"(?:surround|wrap) it (?:with|in) brackets"#) {
            return [.transfer(.init(source: "ISBN", app: m[2], field: m[1], format: .citation))]
        }
        if let m = match(#"(?:continue|extend) (?:the )?(?:series|sequence) (?:in|into|for) (?:the )?next "# + quantity + #" cells?"#),
           let n = count(m[1]), (1...4).contains(n) { return [.series(n)] }
        if let m = match(#"(double|triple) (?:the )?(?:current )?tempo"# + then + tap + " " + label) {
            return [.transform("BPM now", "Tempo", factor: m[1].lowercased() == "double" ? 2 : 3, offset: 0), .press(m[2])]
        }
        if let m = match(#"(increase|decrease|raise|lower) (?:the )?(?:listed |visible )?stock by "# + quantity + #" units?"# + then + #"record (?:the )?adjustment"#),
           let n = count(m[2]), n > 0 {
            let down = ["lower", "decrease"].contains(m[1].lowercased())
            return [.transform("Stock", "New stock", factor: 1, offset: down ? -n : n), .press("Record adjustment")]
        }
        if match(#"renew (?:the )?loan (?:due (?:soonest|first)|with the earliest due date)"#) != nil { return [.earliestLoan] }
        if let m = match(#"(?:move|drag) (?:the )?"# + label + #" (?:into|to|onto) "# + label + #",? (?:leaving|keeping) (?:the )?"# + label + #" (?:alone|unchanged)"#),
           m[1].lowercased() != m[3].lowercased() {
            return [.move(m[1], m[2]), .keep(m[3], nil)]
        }
        if let m = match(#"(?:move|drag) "# + label + #" (?:into|to|onto) "# + label + then + #"(hide|show) "# + label) {
            return [.move(m[1], m[2]), .flag(m[4], m[3].lowercased() == "show")]
        }
        if let m = match(#"(?:compress|archive) "# + label + #" (?:into|as) (?:a )?(zip|tar) (?:named|called) "# + label + #" without moving (?:the )?originals"#) {
            return [.panel("Compress " + m[1]), .field("Archive name", m[3]), .choice("Format", m[2].uppercased()), .press("Compress")]
        }
        if match(#"open versions"# + then + #"compare (?:the )?previous version (?:with|to) (?:the )?current (?:one|version) without restoring"#) != nil {
            return [.panel("Versions"), .press("Compare with previous")]
        }
        if let m = match(#"replace all (?:instances|occurrences) of "# + label + #" with "# + label + #",? (?:matching )?whole words only"#),
           m[1] != m[2] {
            return [.panel("Find and replace"), .field("Find", m[1]), .field("Replacement", m[2]), .flag("Whole words", true), .press("Replace all")]
        }
        if let m = match(#"(?:navigate|go|jump) to page ([1-9][0-9]{0,5}) (?:using|via) (?:the )?page jump dialog"#) {
            return [.panel("Go to page"), .field("Page", m[1]), .press("Jump")]
        }
        if let m = match(#"(?:make|create|insert) (?:a )?(bar|line|pie) chart with (?:the )?legend (underneath|below|above|on the left|on the right)(?: it)?"#) {
            let positions = ["underneath": "Bottom", "below": "Bottom", "above": "Top", "on the left": "Left", "on the right": "Right"]
            guard let position = positions[m[2].lowercased()] else { return nil }
            return [.panel("Insert chart"), .choice("Type", m[1].capitalized), .choice("Legend", position), .press("Insert")]
        }
        if let m = match(#"assign ticket #?([0-9]{1,9}) to "# + label + then + #"set (?:its |the )?priority to (high|low|normal|urgent)"#) {
            return [.panel("Ticket " + m[1]), .choice("Assignee", m[2]), .choice("Priority", m[3].capitalized)]
        }
        if match(#"(?:copy|duplicate) (?:just|only) (?:the )?checklist into a new card"# + then + #"leave comments behind"#) != nil {
            return [.panel("Duplicate card"), .flag("Include checklist", true), .flag("Include comments", false), .press("Make copy")]
        }
        if let m = match(#"(?:insert|add) (?:a )?marker (?:called|named) "# + label + #" at (?:the )?current position"#) {
            return [.panel("New marker"), .field("Marker name", m[1]), .keep("Position", nil), .press("Add marker")]
        }
        if match(#"crop to (?:a )?square cent(?:er|r)ed on (?:the )?subject"#) != nil {
            return [.panel("Crop"), .choice("Aspect", "1:1"), .press("Center on subject"), .press("Apply crop")]
        }
        // Only select a lossless codec automatically when the visible menu resolves it.
        if let m = match(#"export (?:a )?(flac|alac|wav|lossless) stereo mix at (44\.1|48|96|192) khz"#) {
            let codec: Edit = m[1].lowercased() == "lossless" ? .losslessCodec : .choice("Codec", m[1].uppercased())
            return [.panel("Bounce"), codec, .keep("Stereo", true),
                    .choice("Rate", m[2] + " kHz"), .press("Export")]
        }
        return form(text)
    }

    /// Control aliases for common scheduling, filtering and document forms.
    private static func form(_ text: String) -> [Edit]? {
        func match(_ pattern: String) -> [String]? { IntentParser.match(text, "^" + pattern + "$") }
        if match(#"decline (?:just|only) this occurrence,? without cancel(?:l)?ing (?:future meetings|the series)"#) != nil {
            return [.press("Decline occurrence")]
        }
        if let m = match(#"(?:show|enable) (?:the )?second time zone"# + then + #"use "# + label + #" for it"# + then + #"keep "# + label + #" as (?:the )?primary city"#) {
            return [.require("Primary city", m[2]), .flag("Second time zone", true), .choice("Secondary city", m[1])]
        }
        let time = #"((?:[01][0-9]|2[0-3]):[0-5][0-9])"#
        if let m = match(#"(?:reserve|block) "# + time + #" (?:through|to|until) "# + time + #" as busy"# + then + #"save (?:the )?block"#), m[1] < m[2] {
            return [.field("Start", m[1]), .field("End", m[2]), .flag("Busy", true), .press("Save block")]
        }
        if let m = match(#"(?:only show|show only) (images|videos|documents) (?:larger than|over) ([1-9][0-9]{0,4}) mb"# + then + #"(?:run|apply) (?:the )?filter"#) {
            return [.choice("Kind", m[1].capitalized), .field("Minimum MB", m[2]), .press("Filter")]
        }
        if let m = match(#"format (?:the )?selection as (?:a )?(percentage|number|currency) with "# + quantity + #" decimal places?"#),
           let n = count(m[2]), (0...9).contains(n) {
            return [.choice("Cell format", m[1].capitalized), .field("Decimal places", String(n))]
        }
        if let m = match(#"(?:move|set) (?:the )?due date to ([1-9]|[12][0-9]|3[01]) ([a-z]+)"# + then + #"(?:alert|notify) (?:the )?owner the (?:previous day|day before)"#),
           let day = Int(m[1]), let limit = monthDays[m[2].lowercased()], day <= limit {
            return [.field("Due date", m[1] + " " + m[2].capitalized), .choice("Reminder", "Day before"),
                    .flag("Notify owner", true), .press("Apply")]
        }
        if match(#"(?:reverse|swap) (?:the )?(?:current )?route,? (?:keeping|preserving) (?:the )?departure time"#) != nil {
            return [.keep("Departure", nil), .press("Swap stations")]
        }
        if let m = match(#"(?:filter out|exclude) routes with transfers"# + then + #"show (?:the )?(cheapest|fastest) first"#) {
            return [.flag("Direct only", true), .choice("Sort", m[1].capitalized), .press("Update routes")]
        }
        if let m = match(#"(?:pick|choose|select) (?:an? )?(window|aisle) seat in (?:the )?quiet coach(?:\. (?:do not|don't) buy a ticket| without buying a ticket)?"#) {
            return [.choice("Seat", m[1].capitalized), .flag("Quiet coach", true)]
        }
        if let m = match(#"(?:search|look) for fares for "# + quantity + #" adults?,? "# + quantity + #" child(?:ren)? and no bikes"#),
           let adults = count(m[1]), let kids = count(m[2]), (1...20).contains(adults), (0...20).contains(kids) {
            return [.field("Adults", String(adults)), .field("Children", String(kids)), .require("Bikes", "0"), .press("Search fares")]
        }
        if let m = match(#"fade out over "# + quantity + #" seconds?"# + then + #"(?:audition|preview) (?:the )?ending"#),
           let n = count(m[1]), n > 0 {
            return [.field("Fade out seconds", String(n)), .press("Play end")]
        }
        if match(#"show prices (?:including|with) tax"# + then + #"hide (?:products|items) that are out of stock"#) != nil {
            return [.flag("Include tax", true), .flag("Show unavailable", false)]
        }
        if let m = match(#"compare "# + label + #" delivery (?:to|with) "# + label + #" delivery without placing an order"#),
           m[1].lowercased() != m[2].lowercased() {
            return [.choice("First method", m[1].capitalized), .choice("Second method", m[2].capitalized), .press("Compare")]
        }
        if let m = match(#"save (?:a )?"# + quantity + #"[ -]star review (?:titled|called) "# + label + #" as a draft"#),
           let stars = count(m[1]), (1...5).contains(stars) {
            return [.choice("Stars", String(stars)), .field("Review title", m[2]), .press("Save draft")]
        }
        if let m = match(#"set (?:the )?loan period to "# + quantity + #" (weeks?|days?) for books only"#),
           let n = count(m[1]), n > 0 {
            let days = n * (m[2].lowercased().hasPrefix("week") ? 7 : 1)
            return [.choice("Book loan", "\(days) days"), .keep("DVD days", nil)]
        }
        if let m = match(#"(?:only show|show only) ([a-z]+) (audiobooks|ebooks) (?:that are )?available now"#) {
            return [.choice("Language", m[1].capitalized), .choice("Medium", String(m[2].dropLast()).capitalized), .flag("Available now", true)]
        }
        if let m = match(#"(?:select|choose|pick) "# + label + #" for pickup"# + then + #"join (?:the )?hold queue"#) {
            return [.choice("Pickup", m[1]), .press("Join queue")]
        }
        if let m = match(#"save page ([1-9][0-9]{0,5}) as (?:the )?(?:current )?reading position without marking (?:the )?book finished"#) {
            return [.field("Page", m[1]), .keep("Finished", false), .press("Save position")]
        }
        if let m = match(#"(?:select|choose) (jpeg|png|webp), set quality to ([1-9][0-9]?|100)"# + then + #"keep metadata (off|on) for (?:the )?exported copy"#) {
            return [.choice("Format", m[1].uppercased()), .field("Quality", m[2]),
                    .keep("Include metadata", m[3].lowercased() == "on"), .press("Export copy")]
        }
        return nil
    }

    static let monthDays = ["jan": 31, "feb": 28, "mar": 31, "apr": 30, "may": 31, "jun": 30,
                            "jul": 31, "aug": 31, "sep": 30, "oct": 31, "nov": 30, "dec": 31]
}
