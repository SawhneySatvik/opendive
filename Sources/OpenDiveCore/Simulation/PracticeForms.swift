import Foundation

extension ScenarioSuite {
    /// Fictional desktops for CLI practice. No clock, notification or file access.
    public static func practiceForm(_ name: String) -> SimDesktop? {
        let nodes: [SimNode]
        switch name {
        case "planner":
            nodes = ["Reminder", "Alarm"].flatMap { kind in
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
        case "studio":
            nodes = [field("width", "Width", "20"), field("height", "Height", "40"),
                     field("delay", "Delay (ms)", "100"), check("grid", "ShowGrid"),
                     field("caption", "Caption", "Draft"), button("apply", "Apply", [.log("applied")])]
        default: return nil
        }
        let app = SimApp(name.capitalized, bundleID: "test.opendive." + name, pid: 1502,
                         windows: [SimWindow("main", title: "Practice", nodes: nodes)])
        return SimDesktop(apps: [app], frontmost: app.name)
    }
}
