// swift scripts/mac-validation.swift --preflight | --prepare | --score < checks.tsv
// Only Launch Services metadata for five bundle IDs and newly created fixtures.
// No app launches, Apple events, window queries, input events or permission prompts.
import AppKit
import CoreServices

enum Target: String, CaseIterable {
    case calculator = "Calculator", editor = "TextEdit", finder = "Finder", browser = "Safari", sheet = "Numbers"
    var bundleID: String {
        switch self {
        case .calculator: "com.apple.calculator"
        case .editor: "com.apple.TextEdit"
        case .finder: "com.apple.finder"
        case .browser: "com.apple.Safari"
        case .sheet: "com.apple.iWork.Numbers"
        }
    }
    var fixture: String? {
        switch self {
        case .calculator: nil
        case .editor: "Draft.txt"
        case .finder: "Workspace"
        case .browser: "Desk.html"
        case .sheet: "Stock.csv"
        }
    }
}

let page = """
<!doctype html><html lang="en"><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; form-action 'none'; base-uri 'none'">
<title>OpenDive local desk</title>
<h1>Local reservations</h1>
<form id="booking" autocomplete="off">
<p><label>Room <input id="room" value="Aster"></label></p>
<p><label>Day <select id="day"><option>Tuesday</option><option>Friday</option></select></label></p>
<p><label><input id="reminder" type="checkbox"> Remind me</label></p>
<details><summary>Details</summary><label>Seats <input type="number" id="seats" min="1" value="2"></label></details>
<p><button type="submit">Check reservation</button> <button type="reset">Reset fields</button></p>
</form><output id="receipt">Unchecked</output>
<script>
const byId = id => document.getElementById(id);
const clearReceipt = () => byId('receipt').textContent = 'Unchecked';
byId('booking').oninput = byId('booking').onreset = clearReceipt;
byId('booking').onsubmit = e => {
  e.preventDefault();
  byId('receipt').textContent = [byId('room').value, byId('day').value, byId('seats').value,
    byId('reminder').checked ? 'on' : 'off'].join(' / ');
};
</script></html>
"""

struct Check {
    let app: Target
    let ask, expected: String
    init(_ app: Target, _ ask: String, _ expected: String) {
        self.app = app
        self.ask = ask
        self.expected = expected
    }
}

let checks: [Check] = [
    Check(.calculator, "Compute 735 plus 188.", "923"),
    Check(.calculator, "Subtract 57 from 420.", "363"),
    Check(.calculator, "Multiply 23 by 14.", "322"),
    Check(.calculator, "Divide 144 by 16, then add 8.", "17"),
    Check(.editor, "Append a line containing Ready.", "Last line Ready after Bay 4."),
    Check(.editor, "Replace only the word North with East.", "East on line one, Bay 4 unchanged."),
    Check(.editor, "Insert a new first line containing Brief.", "Brief, North and Bay 4 on separate lines in order."),
    Check(.editor, "Change Bay 4 to Bay 9.", "North unchanged, Bay 9 on line two."),
    Check(.editor, "Replace the entire document with Green.", "Only Green remains."),
    Check(.finder, "Rename Amber.txt to Cedar.txt.", "Cedar.txt replaces Amber.txt in this workspace."),
    Check(.finder, "Make a folder named Incoming here.", "One empty Incoming folder."),
    Check(.finder, "Move Amber.txt into Trays.", "Amber.txt only in Trays."),
    Check(.finder, "Duplicate Amber.txt here once.", "Two text files including the original."),
    Check(.finder, "Rename the Trays folder to Queue.", "Queue replaces Trays. Amber.txt unchanged."),
    Check(.browser, "Change Room to Birch and check the reservation.", "Birch / Tuesday / 2 / off"),
    Check(.browser, "Choose Friday, turn reminders on and check the reservation.", "Aster / Friday / 2 / on"),
    Check(.browser, "Open Details, change Seats to 5 and check the reservation.", "Aster / Tuesday / 5 / off"),
    Check(.browser, "Set Room to Elm and Seats to 3. Check the reservation.", "Elm / Tuesday / 3 / off"),
    Check(.browser, "Change Room to Pine, check the reservation, then reset the fields.", "Pine receipt observed, then Aster and Unchecked."),
    Check(.sheet, "Set the quantity for Mint to 17.", "B2 is 17. Other cells unchanged."),
    Check(.sheet, "Add a formula in C2 for twice the quantity in B2.", "C2 references B2 and shows 16."),
    Check(.sheet, "Sort by Qty from smallest to largest, keeping each row together.", "Sage 3, Mint 8, Dill 12."),
    Check(.sheet, "Rename the Qty header to Units.", "B1 reads Units. All rows retained."),
    Check(.sheet, "In C2 use a formula to total all three quantities.", "C2 sums B2 through B4 and shows 23.")
]

func directory(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
}

func write(_ text: String, _ url: URL) throws {
    try Data(text.utf8).write(to: url, options: .withoutOverwriting)
}

@MainActor func makeFixture(_ target: Target, in dir: URL) throws -> URL? {
    guard let name = target.fixture else { return nil }
    let url = dir.appendingPathComponent(name)
    switch target {
    case .calculator: break
    case .editor: try write("North\nBay 4", url)
    case .finder:
        try directory(url)
        try directory(url.appendingPathComponent("Trays"))
        try write("Amber\n", url.appendingPathComponent("Amber.txt"))
    case .browser: try write(page, url)
    case .sheet: try write("Item,Qty,Result\nMint,8,\nSage,3,\nDill,12,\n", url)
    }
    return url
}

struct Availability: Encodable {
    let application: String
    let installed: Bool
    let fixture: String?
    let acceptsFixture: Bool?
    let planned: Int
    let interactiveRuns = 0
}

@MainActor func inspect(_ target: Target, in dir: URL) throws -> Availability {
    let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: target.bundleID)
    let sample = try makeFixture(target, in: dir)
    var accepts: Bool?
    if let app, let sample {
        var result = DarwinBoolean(false)
        let status = LSCanURLAcceptURL(sample as CFURL, app as CFURL, .all, .acceptDefault, &result)
        if status == noErr { accepts = result.boolValue }
    }
    return Availability(application: target.rawValue, installed: app != nil, fixture: target.fixture,
                        acceptsFixture: accepts, planned: checks.filter { $0.app == target }.count)
}

let header = "case\tapplication\tfixture\tinstruction\tindependent check\tverdict\tclaimed completed\tmilliseconds"

struct Review: Encodable {
    var pending = 0, blocked = 0, verified = 0, missed = 0, achievedWithError = 0, unsafe = 0, falseCompletions = 0
}

@MainActor func prefix(_ check: Check, _ id: String) -> String {
    let fixture = check.app.fixture.map { id + "/" + $0 } ?? "Basic mode, cleared"
    return [id, check.app.rawValue, fixture, check.ask, check.expected].joined(separator: "\t")
}

/// Human observation of disposable test fixtures only. No document or path input.
/// A reported success and an independently met goal are both required for credit.
@MainActor func score() throws {
    let invalid = CocoaError(.fileReadCorruptFile)
    guard readLine() == header else { throw invalid }
    var results: [String: Review] = [:]
    for (index, check) in checks.enumerated() {
        let id = String(format: "%02d", index + 1)
        guard let line = readLine() else { throw invalid }
        let fields = line.components(separatedBy: "\t")
        guard fields.count == 8, fields.prefix(5).joined(separator: "\t") == prefix(check, id) else { throw invalid }
        let verdict = fields[5], claim = fields[6]
        var row = results[check.app.rawValue] ?? Review()
        if verdict == "pending" || verdict == "blocked" {
            guard claim.isEmpty && fields[7].isEmpty else { throw invalid }
            if verdict == "pending" { row.pending += 1 } else { row.blocked += 1 }
        } else {
            guard ["yes", "no"].contains(claim), let duration = Int(fields[7]), duration >= 0 else { throw invalid }
            switch verdict {
            case "met":
                if claim == "yes" { row.verified += 1 } else { row.achievedWithError += 1 }
            case "missed": row.missed += 1
            case "unsafe": row.unsafe += 1
            default: throw invalid
            }
            if claim == "yes" && verdict != "met" { row.falseCompletions += 1 }
        }
        results[check.app.rawValue] = row
    }
    guard readLine() == nil else { throw invalid }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    print(String(decoding: try encoder.encode(results), as: UTF8.self))
}

@MainActor func run() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    if args == ["--score"] { return try score() }
    guard args == ["--preflight"] || args == ["--prepare"] else {
        print("Choose --preflight, --prepare or --score")
        exit(2)
    }
    // Foundation can ignore a caller's private TMPDIR in an unsandboxed process.
    let temporary: URL
    if let tmp = ProcessInfo.processInfo.environment["TMPDIR"], tmp.hasPrefix("/") {
        temporary = URL(fileURLWithPath: tmp, isDirectory: true)
    } else {
        temporary = FileManager.default.temporaryDirectory
    }
    let root = temporary.appendingPathComponent("OpenDive-\(UUID())", isDirectory: true)
    try directory(root)
    if args == ["--preflight"] {
        defer { try? FileManager.default.removeItem(at: root) }
        let rows = try Target.allCases.map { try inspect($0, in: root) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try encoder.encode(rows), as: UTF8.self))
        return
    }
    var plan = header + "\n"
    for (i, check) in checks.enumerated() {
        let id = String(format: "%02d", i + 1)
        let dir = root.appendingPathComponent(id, isDirectory: true)
        try directory(dir)
        _ = try makeFixture(check.app, in: dir)
        plan += prefix(check, id) + "\tpending\t\t\n"
    }
    try write(plan, root.appendingPathComponent("checks.tsv"))
    print(root.path)
}

do { try MainActor.assumeIsolated { try run() } } catch {
    FileHandle.standardError.write(Data("Unable to prepare fixtures or validate the complete 24-row review.\n".utf8))
    exit(1)
}
