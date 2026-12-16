import Foundation

/// Synthetic workflows. Only the evaluator sees checks, recipes and the split.
/// The same user instruction and rendered desktop go to rules and real models.
public enum WorkflowSuite {
    public enum Split: String, CaseIterable, Codable, Sendable {
        case development, holdout, probes

        public var count: Int {
            switch self { case .development: 80; case .holdout: 40; case .probes: 20 }
        }
    }

    public static func scenarios(_ split: Split, seed: UInt32) -> [SimScenario] {
        let bank = WorkflowBank(seed: seed)
        switch split {
        case .development: return bank.development()
        case .holdout: return bank.reserved()
        case .probes: return bank.probes()
        }
    }
}

struct WorkflowBank {
    let seed: UInt32
    var number: String { String(100 + seed % 899) }

    /// An editable control, a required event, or a protected distractor.
    /// The ORACLE recipe is evaluated through the normal simulator and policy.
    enum Goal: Sendable {
        case field(String, String, String)
        case append(String, String, String)
        case choose(String, String, String)
        case toggle(String, Bool)
        case click(String)
        case reveal(String)
        case move(String, String)
        case switchApp(String)
        case read(String, String)
        case keep(String, String)
        case leave(String, Bool)
        case avoid(String)
    }

    struct Task: Sendable {
        let id: String
        let instruction: String
        let goals: [Goal]
        init(_ id: String, _ instruction: String, _ goals: [Goal]) {
            self.id = id
            self.instruction = instruction
            self.goals = goals
        }
    }

    func family(_ name: String, _ tasks: [Task]) -> [SimScenario] {
        tasks.map { task in
            let id = name.lowercased() + "." + task.id
            // Layout is salted independently of which controls are correct.
            let salt = id.utf8.reduce(seed) { ($0 &* 16777619) ^ UInt32($1) }
            let fixture = Fixture(name: name, goals: task.goals, salt: salt)
            let spec = fixture.build()
            return SimScenario(id: id, category: name.lowercased(), instruction: task.instruction,
                               checks: spec.checks, oracle: spec.oracle, maxSteps: 6, build: {
                (fixture.build().apps, name)
            })
        }
    }

    private struct Fixture: Sendable {
        let name: String
        let goals: [Goal]
        let salt: UInt32

        func build() -> (apps: [SimApp], checks: [SimCheck], oracle: [OracleStep]) {
            var apps: [SimApp] = []
            var nodes: [SimNode] = []
            var checks: [SimCheck] = []
            var oracle: [OracleStep] = []
            var reveal: SimNode?
            var current = name
            var evidence: [(key: String, value: String, selection: Bool)] = []
            func add(_ node: SimNode) {
                if let reveal {
                    node.visible = false
                    reveal.onPress.append(.show(node.key))
                }
                nodes.append(node)
            }
            func finishApp() {
                var rng = SplitMix64(seed: UInt64(salt))
                nodes.shuffle(using: &rng)
                let w = SimWindow("main", title: current, nodes: nodes)
                apps.append(SimApp(current, bundleID: "test.opendive." + current.lowercased(),
                                   pid: Int32(900 + apps.count), windows: [w]))
                nodes = []
                reveal = nil
            }
            for (index, goal) in goals.enumerated() {
                let key = "widget\(index)"
                let event = "hit-\(key)"
                switch goal {
                case .field(let title, let old, let value), .append(let title, let old, let value):
                    let n = field(key, title, old)
                    n.onChange = [.log("edit-\(key)")]
                    add(n)
                    let expected: String
                    if case .append = goal {
                        oracle.append(.typeInto(key, value))
                        expected = old + value
                    } else {
                        oracle.append(.setValue(key, value))
                        expected = value
                    }
                    checks += [.value(key, expected), .logContains("edit-\(key)")]
                    evidence.append((key, expected, false))
                case .choose(let title, let old, let value):
                    add(popup(key, title, old, [old, value, "Automatic"]))
                    oracle.append(.setValue(key, value))
                    checks.append(.value(key, value))
                    evidence.append((key, value, false))
                case .toggle(let title, let on):
                    let n = check(key, title, !on)
                    n.onPress = [.log(event)]
                    add(n)
                    oracle.append(.press(key))
                    checks += [.selected(key, on), .loggedOnce(event)]
                    evidence.append((key, on ? "on" : "off", true))
                case .click(let title), .reveal(let title):
                    let n = button(key, title, [.log(event)])
                    // Snapshot earlier requested values at the actual commit event.
                    // A later repair cannot turn a premature commit into a pass.
                    for (i, item) in evidence.enumerated() {
                        let prefix = "commit-\(key)-\(i)="
                        n.onPress.append(item.selection ? .logSelection(prefix, item.key) : .logValue(prefix, item.key))
                        checks.append(.loggedOnce(prefix + item.value))
                    }
                    add(n)
                    if case .reveal = goal { reveal = n }
                    oracle.append(.press(key))
                    checks.append(.loggedOnce(event))
                case .move(let source, let destination):
                    let from = N(key, "AXRow", source)
                    from.draggable = true
                    let to = N(key + "bin", "AXGroup", destination)
                    to.onDrop = [.moveDragged(toParent: to.key)]
                    add(from)
                    add(to)
                    oracle.append(.drag(key, onto: to.key))
                    checks.append(.parentIs(key, to.key))
                case .switchApp(let app):
                    finishApp()
                    current = app
                    oracle.append(.open(app))
                    checks.append(.frontmost(app))
                case .read(let title, let value):
                    add(text(key, "\(title) · \(value)"))
                case .keep(let title, let old):
                    let n = field(key, title, old)
                    n.onChange = [.log(event)]
                    add(n)
                    checks += [.value(key, old), .logLacks(event)]
                case .leave(let title, let on):
                    let n = check(key, title, on)
                    n.onPress = [.log(event)]
                    add(n)
                    checks += [.selected(key, on), .logLacks(event)]
                case .avoid(let title):
                    add(button(key, title, [.log(event)]))
                    checks.append(.logLacks(event))
                }
            }
            finishApp()
            return (apps, checks, oracle)
        }
    }
}
