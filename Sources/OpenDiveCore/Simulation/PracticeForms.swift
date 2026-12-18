import Foundation

extension ScenarioSuite {
    /// Fictional desktops for CLI practice. No clock, notification or file access.
    public static func practiceForm(_ name: String, renderer: (any SimRenderer)? = nil) -> SimDesktop? {
        func entries(_ kinds: [String]) -> [SimNode] {
            kinds.flatMap { kind in
                let id = kind.lowercased()
                return [
                    field(id + ".time", kind + " time", ""),
                    field(id + ".label", kind + " label", ""),
                    button(id + ".save", "Save " + kind, [
                        .recordEntry(receipt: id + ".saved", time: id + ".time", label: id + ".label")
                    ]),
                    N(id + ".saved", "AXStaticText", "Saved " + kind, "")
                ]
            }
        }
        let nodes: [SimNode]
        switch name {
        case "planner": nodes = entries(["Reminder", "Alarm"])
        case "studio", "workspace":
            nodes = [field("width", "Width", "20"), field("height", "Height", "40"),
                     field("delay", "Delay (ms)", "100"), check("grid", "ShowGrid"),
                     field("caption", "Caption", "Draft"), button("apply", "Apply", [.log("applied")])]
        default: return nil
        }
        if name == "workspace" {
            func stage(_ name: String, _ pid: Int32, _ controls: [SimNode]) -> SimApp {
                SimApp(name, bundleID: "test.opendive.workspace." + name.lowercased(), pid: pid,
                       windows: [SimWindow("main", title: "Practice", nodes: controls)])
            }
            let apps = [stage("Studio", 1600, nodes),
                        stage("Mixer", 1601, [field("m.gain", "Gain", "4"), check("m.echo", "Echo"),
                                             field("m.balance", "Balance", "0")]),
                        stage("Editor", 1602, [field("e.title", "Title", ""), check("e.wrap", "Word Wrap")]),
                        stage("Reminders", 1603, entries(["Reminder"])),
                        stage("Clock", 1604, entries(["Alarm"]))]
            return SimDesktop(apps: apps, frontmost: "Studio", renderer: renderer)
        }
        let app = SimApp(name.capitalized, bundleID: "test.opendive." + name, pid: 1502,
                         windows: [SimWindow("main", title: "Practice", nodes: nodes)])
        return SimDesktop(apps: [app], frontmost: app.name, renderer: renderer)
    }
}
