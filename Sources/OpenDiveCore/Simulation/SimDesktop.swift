import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Effects triggered by simulated UI interactions.
public indirect enum SimEffect: Sendable, Hashable {
    case setValue(String, String)
    case appendValue(String, String)
    case setSelected(String, Bool)
    case toggleSelected(String)
    case show(String)
    case hide(String)
    case enable(String, Bool)
    case openWindow(app: String, window: String)
    case closeWindow(app: String, window: String)
    case activate(String)
    case focus(String)
    case log(String)
    case after(ms: Double, [SimEffect])
    /// Moves the node being dragged under the node `parent` (drop targets).
    case moveDragged(toParent: String)
    case setWindowTitle(app: String, window: String, title: String)
    /// Appends `prefix + value of node` to the event log.
    case logValue(String, String)
    case logSelection(String, String)
    /// Save a snapshot of the two visible practice fields at the press.
    case recordEntry(receipt: String, time: String, label: String)
}

/// Simulated accessibility element (reference type; mutated only inside `SimDesktop`).
public final class SimNode: @unchecked Sendable {
    public let key: String
    public var role: String
    public var title: String
    public var value: String?
    public var placeholder: String?
    public var enabled = true
    public var selected = false
    public var secure = false
    public var visible = true
    public var isDefault = false
    public var isCancel = false
    public var draggable = false
    /// Becomes visible once the window is scrolled at least this far (lazy lists).
    public var revealAtScroll: Int?
    public var options: [String] = []
    public var onPress: [SimEffect] = []
    public var onDrop: [SimEffect] = []
    /// Fired when the value changes through set-value or typing.
    public var onChange: [SimEffect] = []
    /// Fired when Return is pressed in this (single-line) field.
    public var onSubmit: [SimEffect] = []
    public var children: [SimNode] = []
    public var frame: CGRect = .zero
    weak var parent: SimNode?

    public init(_ key: String, _ role: String, _ title: String = "", value: String? = nil, children: [SimNode] = []) {
        self.key = key
        self.role = role
        self.title = title
        self.value = value
        self.children = children
        for c in children { c.parent = self }
    }

    @discardableResult public func with(_ f: (SimNode) -> Void) -> SimNode { f(self); return self }

    var editable: Bool { ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXCell"].contains(role) }

    var axActions: [String] {
        var a: [String] = []
        switch role {
        case "AXButton", "AXCheckBox", "AXRadioButton", "AXLink", "AXMenuItem", "AXPopUpButton", "AXRow", "AXTab", "AXSwitch": a.append("AXPress")
        default: break
        }
        if editable || role == "AXPopUpButton" { a.append("AXSetValue") }
        return a
    }

    func add(_ c: SimNode) { children.append(c); c.parent = self }
}

public final class SimWindow: @unchecked Sendable {
    public let key: String
    public var title: String
    public var frame: CGRect
    public var nodes: [SimNode]
    public var isModal: Bool
    public var visible: Bool
    public var scrollOffset = 0
    public var focusedKey: String?

    public init(_ key: String, title: String, frame: CGRect = CGRect(x: 120, y: 80, width: 900, height: 700), modal: Bool = false,
                visible: Bool = true, nodes: [SimNode]) {
        self.key = key
        self.title = title
        self.frame = frame
        self.nodes = nodes
        self.isModal = modal
        self.visible = visible
    }
}

public final class SimApp: @unchecked Sendable {
    public let name: String
    public let bundleID: String
    public let pid: Int32
    public var windows: [SimWindow]
    public var running: Bool
    public var shortcuts: [String: [SimEffect]]

    public init(_ name: String, bundleID: String, pid: Int32, running: Bool = true, windows: [SimWindow], shortcuts: [String: [SimEffect]] = [:]) {
        self.name = name
        self.bundleID = bundleID
        self.pid = pid
        self.windows = windows
        self.running = running
        self.shortcuts = shortcuts
    }
}

public struct SimError: Error, CustomStringConvertible, Sendable {
    public var description: String
    init(_ d: String) { description = d }
}

/// Renders simulator state to an image for vision models and real encoding costs (implemented in
/// OpenDiveMac with Core Graphics).
public protocol SimRenderer: Sendable {
    func render(_ snapshot: DesktopState, size: CGSize, region: CGRect?, limits: ImageLimits, preferredLongEdge: Int?) throws -> EncodedImage
}

public struct SimConfig: Sendable, Hashable {
    /// Simulated application response latency applied to press/key effects.
    public var appLatencyMs: Double = 0
    /// Simulated cost of a screenshot capture+encode when no renderer is attached.
    public var screenshotCostMs: Double = 0
    /// Simulated accessibility snapshot latency.
    public var observeCostMs: Double = 0
    public var ocr: [OCRSpan] = []
    public init() {}
}

/// Deterministic macOS-like desktop: apps, windows, accessibility trees, focus, keyboard,
/// scrolling, dialogs, delayed responses and drag-and-drop. Implements both perception and
/// execution protocols so the full agent pipeline runs without TCC permissions.
public actor SimDesktop: DesktopObserver, ActionBackend {
    public private(set) var apps: [SimApp]
    public private(set) var frontmost: String
    public private(set) var log: [String] = []
    public var config: SimConfig
    let renderer: (any SimRenderer)?
    let clock: any MonotonicClock
    private var version: UInt64 = 0
    private var mutations: [(ns: UInt64, rect: CGRect)] = []
    private var pending: [(dueNs: UInt64, effects: [SimEffect])] = []
    private var cursor = CGPoint(x: 720, y: 450)
    private var selectAll = false
    private var dragging: String?
    private var spotlight: String?
    private var disturbances: [Disturbance] = []
    private var physicalActions = 0
    public let display = DisplayInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2, isMain: true)
    public private(set) var executedKinds: [String] = []

    public init(apps: [SimApp], frontmost: String, config: SimConfig = SimConfig(), renderer: (any SimRenderer)? = nil,
                clock: any MonotonicClock = SystemMonotonicClock()) {
        self.apps = apps
        self.frontmost = frontmost
        self.config = config
        self.renderer = renderer
        self.clock = clock
        for a in apps { for w in a.windows { Self.expandPopups(w.nodes); Self.link(w.nodes, parent: nil) } }
    }

    /// Gives every popup button a hidden menu of its options (opened by clicking/pressing it).
    static func expandPopups(_ nodes: [SimNode]) {
        for n in nodes {
            if n.role == "AXPopUpButton", !n.options.isEmpty, !n.children.contains(where: { $0.role == "AXMenuItem" }) {
                let keys = n.options.indices.map { "\(n.key).opt.\($0)" }
                for (i, o) in n.options.enumerated() {
                    let item = SimNode(keys[i], "AXMenuItem", o)
                    item.visible = false
                    item.onPress = [.setValue(n.key, o)] + keys.map { .hide($0) }
                    n.add(item)
                }
                n.onPress = keys.map { .show($0) } + n.onPress
            }
            expandPopups(n.children)
        }
    }

    /// Key of the menu item for `value` in popup `key`, if the menu is open (oracle use only).
    public func openPopupItem(_ key: String, value: String) -> String? {
        guard let n = node(key), let i = n.options.firstIndex(where: { $0.caseInsensitiveCompare(value) == .orderedSame }),
              let item = node("\(key).opt.\(i)"), item.visible else { return nil }
        return item.key
    }

    public func isPopup(_ key: String) -> Bool { node(key)?.role == "AXPopUpButton" }

    public func isEnabled(_ key: String) -> Bool { node(key)?.enabled ?? false }

    static func link(_ nodes: [SimNode], parent: SimNode?) {
        for n in nodes { n.parent = parent; link(n.children, parent: n) }
    }

    // MARK: Queries

    func app(_ q: String) -> SimApp? {
        apps.first { $0.name.caseInsensitiveCompare(q) == .orderedSame || $0.bundleID.caseInsensitiveCompare(q) == .orderedSame }
    }

    var front: SimApp? { app(frontmost) }

    func visibleWindows(_ a: SimApp) -> [SimWindow] {
        let v = a.windows.filter(\.visible)
        return v.filter(\.isModal) + v.filter { !$0.isModal }
    }

    func focusedWindow(_ a: SimApp) -> SimWindow? { visibleWindows(a).first }

    func allNodes(_ nodes: [SimNode]) -> [SimNode] { nodes.flatMap { [$0] + allNodes($0.children) } }

    public func node(_ key: String) -> SimNode? {
        for a in apps { for w in a.windows { if let n = allNodes(w.nodes).first(where: { $0.key == key }) { return n } } }
        return nil
    }

    func window(of key: String) -> (SimApp, SimWindow)? {
        for a in apps { for w in a.windows where allNodes(w.nodes).contains(where: { $0.key == key }) { return (a, w) } }
        return nil
    }

    func isShown(_ n: SimNode, in w: SimWindow) -> Bool {
        var cur: SimNode? = n
        while let c = cur {
            if !c.visible { return false }
            if let r = c.revealAtScroll, w.scrollOffset < r { return false }
            cur = c.parent
        }
        return true
    }

    // MARK: Layout

    /// Points scrolled per wheel click.
    static let scrollStep: CGFloat = 40

    /// Whether a laid-out node is inside the window's visible content area (scrolled-off content
    /// is clipped, like a real scroll view).
    func inViewport(_ n: SimNode, _ w: SimWindow) -> Bool {
        n.frame.height <= 1 || (n.frame.minY >= w.frame.minY + 28 && n.frame.maxY <= w.frame.maxY)
    }

    func layout(_ w: SimWindow) {
        var y = w.frame.minY + 36 - CGFloat(w.scrollOffset) * Self.scrollStep
        func h(_ n: SimNode) -> CGFloat {
            switch n.role {
            case "AXTextArea": return 140
            case "AXButton", "AXPopUpButton": return 30
            case "AXTextField", "AXSearchField", "AXComboBox": return 26
            case "AXGroup", "AXList", "AXTable", "AXScrollArea", "AXOutline", "AXTabGroup", "AXToolbar": return n.title.isEmpty ? 0 : 20
            default: return 22
            }
        }
        func place(_ nodes: [SimNode], depth: Int) {
            for n in nodes where isShown(n, in: w) {
                let height = h(n)
                let x = w.frame.minX + 20 + CGFloat(depth) * 16
                let width: CGFloat = ["AXButton", "AXCheckBox", "AXRadioButton", "AXLink", "AXTab", "AXPopUpButton"].contains(n.role)
                    ? max(80, CGFloat(n.title.count) * 8 + 32) : w.frame.width - 40 - CGFloat(depth) * 16
                n.frame = CGRect(x: x, y: y, width: width, height: max(height, 1))
                y += height + (height > 0 ? 6 : 0)
                place(n.children, depth: depth + 1)
            }
        }
        place(w.nodes, depth: 0)
    }

    // MARK: DesktopObserver

    public func observe(_ options: ObservationOptions) async throws -> DesktopState {
        processDue()
        if config.observeCostMs > 0 { try await Task.sleep(nanoseconds: Durations.ns(ms: config.observeCostMs)) }
        version += 1
        guard let a = front else {
            return DesktopState(version: version, capturedAtNs: clock.nowNs(), displays: [display], sources: [.simulator])
        }
        var elements: [UIElementSnapshot] = []
        var windows: [WindowSnapshot] = []
        let fw = focusedWindow(a)
        var ordinal = 1
        for (zIndex, w) in visibleWindows(a).enumerated() {
            layout(w)
            windows.append(WindowSnapshot(windowID: nil, title: w.title, frame: w.frame, appPID: a.pid, isFocused: w === fw, isModal: w.isModal))
            func walk(_ nodes: [SimNode], depth: Int, parent: ElementID?) {
                for n in nodes where isShown(n, in: w) {
                    guard inViewport(n, w) else { walk(n.children, depth: depth + 1, parent: parent); continue }
                    let id = ElementID.derive(pid: a.pid, path: n.key, label: "")
                    let focused = w === fw && w.focusedKey == n.key
                    elements.append(UIElementSnapshot(
                        id: id, ordinal: ordinal, role: n.role, subrole: n.secure ? "AXSecureTextField" : nil,
                        title: n.title.isEmpty ? nil : n.title, value: n.secure ? nil : (n.role == "AXCheckBox" || n.role == "AXSwitch" || n.role == "AXRadioButton" ? (n.selected ? "1" : "0") : n.value),
                        placeholder: n.placeholder, identifier: n.key, frame: n.frame.height > 1 ? n.frame : nil,
                        actions: n.axActions, isEnabled: n.enabled, isFocused: focused, isSelected: n.selected, isSecure: n.secure,
                        depth: depth, parent: parent, pid: a.pid, window: zIndex))
                    ordinal += 1
                    walk(n.children, depth: depth + 1, parent: id)
                }
            }
            walk(w.nodes, depth: 1, parent: nil)
        }
        let hash = UInt64(truncatingIfNeeded: mutations.count &* 2654435761) ^ UInt64(truncatingIfNeeded: version)
        return DesktopState(version: version, capturedAtNs: clock.nowNs(), displays: [display],
                            frontmostApp: AppIdentity(bundleID: a.bundleID, name: a.name, pid: a.pid),
                            focusedWindow: windows.first(where: \.isFocused), windows: windows, elements: elements, ocr: config.ocr,
                            frame: FrameDescriptor(sequence: UInt64(mutations.count), timestampNs: clock.nowNs(), displayID: 1,
                                                   pixelWidth: 2880, pixelHeight: 1800, perceptualHash: hash, changeMagnitude: 0),
                            accessibilityComplete: true, sources: [.simulator, .accessibility])
    }

    public func screenshot(limits: ImageLimits, preferredLongEdge: Int?, region: CGRect?) async throws -> EncodedImage {
        let area = region ?? display.frame
        let size = ImageSizing.modelInputSize(sourceWidth: Int(area.width * 2), sourceHeight: Int(area.height * 2), limits: limits,
                                              preferredLongEdge: preferredLongEdge)
        if let renderer {
            let s = try await observe(.semantic)
            return try renderer.render(s, size: CGSize(width: size.width, height: size.height), region: region, limits: limits,
                                       preferredLongEdge: preferredLongEdge)
        }
        if config.screenshotCostMs > 0 { try await Task.sleep(nanoseconds: Durations.ns(ms: config.screenshotCostMs)) }
        // Placeholder image bytes (1x1 PNG); the ImageSpace is exact.
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=")!
        return EncodedImage(data: png, mediaType: "image/png",
                            space: ImageSpace(imageSize: CGSize(width: size.width, height: size.height), screenRect: area))
    }

    public func waitForSettle(sinceNs: UInt64, policy: SettlePolicy) async -> SettleStatus {
        var tracker = SettleTracker(policy: policy, startNs: sinceNs)
        var seen = 0
        while true {
            processDue()
            let now = clock.nowNs()
            for m in mutations.dropFirst(seen) where m.ns >= sinceNs {
                tracker.record(change: FrameChange(changedTiles: [0], magnitude: 0.05, changedRegion: nil, hashDistance: 4, isDuplicate: false), atNs: m.ns)
            }
            seen = mutations.count
            let st = tracker.status(nowNs: now)
            if case .waiting = st {
                if let manual = clock as? ManualClock { manual.advance(ms: 5) } else { try? await Task.sleep(nanoseconds: 5_000_000) }
                continue
            }
            return st
        }
    }

    public func observedMutation(at target: CGRect?, during interval: ClosedRange<UInt64>, minMagnitude: Double) async -> Bool {
        minMagnitude <= 0.05 && mutations.contains { m in
            interval.contains(m.ns) && (m.rect.isNull || target?.intersects(m.rect) == true)
        }
    }

    public func regionChanged(_ rect: CGRect, sinceNs: UInt64) async -> Bool? {
        processDue()
        return mutations.contains { $0.ns > sinceNs && ($0.rect.isNull || $0.rect.intersects(rect)) }
    }

    public func knownApps() async -> [String] { apps.map(\.name) }

    // MARK: ActionBackend

    public func execute(_ action: AuthorizedAction, gate: ExecutionGate, cursor motion: CursorMotion) async throws -> BackendReport {
        try gate.check()
        processDue()
        let p = action.proposal
        executedKinds.append(p.kind.name)
        guard let a = front else { throw SimError("no frontmost app") }
        func resolve() throws -> SimNode {
            switch p.target {
            case .element(let ref):
                guard let w = focusedWindow(a) else { throw SimError("no window") }
                for win in visibleWindows(a) {
                    if let n = allNodes(win.nodes).first(where: { ElementID.derive(pid: a.pid, path: $0.key, label: "") == ref.id }), isShown(n, in: win) {
                        if w.isModal && win !== w { throw SimError("a modal dialog blocks \"\(n.title)\"") }
                        return n
                    }
                }
                throw SimError("element \(ref.name) not found")
            case .point(let pt):
                cursor = pt
                guard let front = focusedWindow(a) else { throw SimError("no window") }
                // Hit-test windows front to back; a modal blocks everything behind it.
                for w in visibleWindows(a) where w.frame.contains(pt) {
                    if front.isModal && w !== front { throw SimError("a modal dialog blocks the click") }
                    layout(w)
                    let hits = allNodes(w.nodes).filter { isShown($0, in: w) && inViewport($0, w) && $0.frame.contains(pt) && $0.frame.height > 1 }
                    guard let n = hits.last else { break }
                    return n
                }
                throw SimError("nothing clickable at (\(Int(pt.x)), \(Int(pt.y)))")
            case .none:
                throw SimError("no target")
            }
        }
        switch p.kind {
        case .press, .click(.left, 1, _):
            let n = try resolve()
            guard n.enabled else { throw SimError("\"\(n.title)\" is disabled") }
            if n.editable { setFocus(n); return BackendReport(semantic: p.kind == .press, detail: "") }
            activate(n)
        case .click(.left, let count, _) where count >= 2:
            let n = try resolve()
            guard n.enabled else { throw SimError("\"\(n.title)\" is disabled") }
            if n.editable { setFocus(n); selectAll = true } else { activate(n) }
        case .click:
            _ = try resolve()  // right/middle clicks: no context menus in the simulator
        case .focus:
            let n = try resolve()
            setFocus(n)
        case .setValue(let v):
            let n = try resolve()
            guard n.enabled else { throw SimError("\"\(n.title)\" is disabled") }
            guard n.editable || n.role == "AXPopUpButton" else { throw SimError("\"\(n.title)\" is not editable") }
            if n.role == "AXPopUpButton", !n.options.isEmpty, !n.options.contains(where: { $0.caseInsensitiveCompare(v) == .orderedSame }) {
                throw SimError("\"\(v)\" is not an option of \(n.title)")
            }
            n.value = n.role == "AXPopUpButton" ? (n.options.first { $0.caseInsensitiveCompare(v) == .orderedSame } ?? v) : v
            mutate(n.frame)
            apply(n.onChange, deferred: true)
        case .typeText(let text) where spotlight != nil:
            spotlight! += text.replacingOccurrences(of: "\n", with: "")
            if text.hasSuffix("\n") { try openSpotlightResult() }
        case .typeText(let text):
            guard let w = focusedWindow(a), let k = w.focusedKey, let n = node(k), n.editable else { throw SimError("no focused text field") }
            for ch in text {
                try gate.check()
                if ch == "\n" {
                    if n.role == "AXTextArea" { n.value = (n.value ?? "") + "\n" }
                    else if !n.onSubmit.isEmpty { apply(n.onChange, deferred: true); apply(n.onSubmit, deferred: true) }
                    else { pressDefault(w) }
                    continue
                }
                if selectAll { n.value = ""; selectAll = false }
                n.value = (n.value ?? "") + String(ch)
            }
            mutate(n.frame)
            apply(n.onChange, deferred: true)
        case .keyPress(let combo, let rep):
            for _ in 0..<max(1, rep) {
                try gate.check()
                try key(combo, in: a)
            }
        case .scroll(_, let dy, _):
            guard let w = focusedWindow(a) else { throw SimError("no window") }
            w.scrollOffset = max(0, w.scrollOffset + dy)
            mutate(w.frame)
        case .moveMouse:
            if let pt = p.target.point { cursor = pt }
        case .drag(let to, _):
            let src = try resolve()
            guard src.draggable else { throw SimError("\"\(src.title)\" cannot be dragged") }
            guard let w = focusedWindow(a) else { throw SimError("no window") }
            layout(w)
            guard let dst = allNodes(w.nodes).filter({ isShown($0, in: w) && $0.frame.contains(to) }).last else { throw SimError("no drop target") }
            dragging = src.key
            apply(dst.onDrop, deferred: true)
            dragging = nil
        case .activateApp(let name):
            guard let t = app(name) else { throw SimError("application \"\(name)\" not found") }
            t.running = true
            frontmost = t.name
            mutate(.null)
        case .mouseDown, .mouseUp, .holdKey:
            break
        default:
            throw SimError("unsupported action \(p.kind.name)")
        }
        if !p.kind.isReadOnly { physicalActions += 1; fireDisturbances() }
        let semantic: Bool = switch p.kind {
        case .press, .setValue, .focus, .activateApp: true
        default: false
        }
        return BackendReport(semantic: semantic, detail: "")
    }

    // MARK: Behaviour

    func setFocus(_ n: SimNode) {
        if let (_, w) = window(of: n.key) { w.focusedKey = n.key }
        selectAll = false
        mutate(n.frame)
    }

    func activate(_ n: SimNode) {
        switch n.role {
        case "AXCheckBox", "AXSwitch":
            n.selected.toggle()
            mutate(n.frame)
        case "AXRadioButton", "AXTab", "AXRow":
            if let siblings = n.parent?.children ?? window(of: n.key).map({ $0.1.nodes }) {
                for s in siblings where s.role == n.role { s.selected = false }
            }
            n.selected = true
            mutate(n.frame)
        default: break
        }
        apply(n.onPress, deferred: true)
    }

    func pressDefault(_ w: SimWindow) {
        if let d = allNodes(w.nodes).first(where: { $0.isDefault && isShown($0, in: w) && $0.enabled }) { activate(d) }
    }

    func key(_ combo: KeyCombo, in a: SimApp) throws {
        if combo.key == "space" && combo.modifiers == [.command] { spotlight = ""; mutate(.null); return }
        if spotlight != nil {
            switch combo.key {
            case "return": try openSpotlightResult()
            case "escape": spotlight = nil; mutate(.null)
            case "delete": if !(spotlight ?? "").isEmpty { spotlight!.removeLast() }
            default: break
            }
            return
        }
        guard let w = focusedWindow(a) else { throw SimError("no window") }
        let focused = w.focusedKey.flatMap { node($0) }
        if let effects = a.shortcuts.first(where: { KeyCombo.parse($0.key) == combo })?.value { apply(effects, deferred: true); return }
        switch (combo.key, Set(combo.modifiers)) {
        case ("tab", []), ("tab", [.shift]):
            let editables = allNodes(w.nodes).filter { $0.editable && isShown($0, in: w) && $0.enabled }
            guard !editables.isEmpty else { return }
            let i = editables.firstIndex { $0.key == w.focusedKey } ?? -1
            let next = combo.modifiers.contains(.shift) ? (i - 1 + editables.count) % editables.count : (i + 1) % editables.count
            setFocus(editables[next])
        case ("return", []):
            if let f = focused, f.role == "AXTextArea" { f.value = (f.value ?? "") + "\n"; mutate(f.frame) }
            else if let f = focused, f.editable, !f.onSubmit.isEmpty { apply(f.onSubmit, deferred: true) }
            else { pressDefault(w) }
        case ("escape", []):
            if let c = allNodes(w.nodes).first(where: { $0.isCancel && isShown($0, in: w) }) { activate(c) }
            else if w.isModal { w.visible = false; mutate(w.frame) }
        case ("a", [.command]):
            selectAll = true
        case ("delete", []):
            if let f = focused, f.editable {
                if selectAll { f.value = ""; selectAll = false } else if var v = f.value, !v.isEmpty { v.removeLast(); f.value = v }
                mutate(f.frame)
            }
        case ("w", [.command]):
            if let x = visibleWindows(a).first(where: { !$0.isModal }) { x.visible = false; mutate(x.frame) }
        default:
            break  // unhandled shortcuts have no effect (like most real apps)
        }
    }

    func apply(_ effects: [SimEffect], deferred: Bool) {
        guard !effects.isEmpty else { return }
        if deferred && config.appLatencyMs > 0 {
            pending.append((clock.nowNs() + Durations.ns(ms: config.appLatencyMs), effects))
            return
        }
        for e in effects { applyOne(e) }
    }

    func applyOne(_ e: SimEffect) {
        switch e {
        case .setValue(let k, let v): if let n = node(k) { n.value = v; mutate(n.frame) }
        case .appendValue(let k, let v): if let n = node(k) { n.value = (n.value ?? "") + v; mutate(n.frame) }
        case .setSelected(let k, let b): if let n = node(k) { n.selected = b; mutate(n.frame) }
        case .toggleSelected(let k): if let n = node(k) { n.selected.toggle(); mutate(n.frame) }
        case .show(let k): if let n = node(k) { n.visible = true; mutate(.null) }
        case .hide(let k): if let n = node(k) { n.visible = false; mutate(.null) }
        case .enable(let k, let b): if let n = node(k) { n.enabled = b; mutate(n.frame) }
        case .openWindow(let ak, let wk):
            if let a = app(ak), let i = a.windows.firstIndex(where: { $0.key == wk }) {
                let w = a.windows.remove(at: i)
                a.windows.insert(w, at: 0)  // a newly opened window becomes key (front)
                w.visible = true; w.scrollOffset = 0; mutate(w.frame)
            }
        case .closeWindow(let ak, let wk):
            if let w = app(ak)?.windows.first(where: { $0.key == wk }) { w.visible = false; mutate(w.frame) }
        case .activate(let ak): if let t = app(ak) { t.running = true; frontmost = t.name; mutate(.null) }
        case .focus(let k): if let n = node(k) { setFocus(n) }
        case .log(let s): log.append(s); mutate(.null)
        case .after(let ms, let es): pending.append((clock.nowNs() + Durations.ns(ms: ms), es))
        case .moveDragged(let parentKey):
            guard let dk = dragging, let src = node(dk), let dst = node(parentKey) else { return }
            if let p = src.parent { p.children.removeAll { $0 === src } } else if let (_, w) = window(of: dk) { w.nodes.removeAll { $0 === src } }
            dst.add(src)
            log.append("moved \(dk) → \(parentKey)")
            mutate(.null)
        case .setWindowTitle(let ak, let wk, let t):
            if let w = app(ak)?.windows.first(where: { $0.key == wk }) { w.title = t; mutate(w.frame) }
        case .recordEntry(let receipt, let time, let label):
            if let saved = node(receipt), let when = node(time)?.value, let what = node(label)?.value {
                saved.value = when + " · " + what
                log.append(receipt + " " + (saved.value ?? ""))
                mutate(saved.frame)
            }
        case .logSelection(let prefix, let k):
            log.append(prefix + (node(k)?.selected == true ? "on" : "off")); mutate(.null)
        case .logValue(let prefix, let k):
            log.append(prefix + (node(k)?.value ?? "")); mutate(.null)
        }
    }

    func openSpotlightResult() throws {
        let q = (spotlight ?? "").trimmingCharacters(in: .whitespaces)
        spotlight = nil
        guard !q.isEmpty, let t = apps.first(where: { $0.name.lowercased().hasPrefix(q.lowercased()) }) else {
            mutate(.null)
            throw SimError("Spotlight found no application for \"\(q)\"")
        }
        t.running = true
        frontmost = t.name
        mutate(.null)
    }

    func fireDisturbances() {
        for d in disturbances where d.afterActions == physicalActions { for e in d.effects { applyOne(e) } }
    }

    /// Arms scenario disturbances (fired after the Nth executed agent action).
    public func arm(_ ds: [Disturbance]) { disturbances = ds; physicalActions = 0 }

    /// Ground-truth frame of a node in global points (oracle use only).
    public func frame(ofKey key: String) -> CGRect? {
        guard let (_, w) = window(of: key), let n = node(key), w.visible, isShown(n, in: w) else { return nil }
        layout(w)
        return inViewport(n, w) ? n.frame : nil
    }

    public func title(ofKey key: String) -> String? {
        guard let n = node(key) else { return nil }
        return n.title.isEmpty ? n.placeholder ?? n.title : n.title
    }

    /// Key of the first visible, shown dismiss button among `keys` in a visible modal (oracle use only).
    public func visibleDismiss(_ keys: [String]) -> String? {
        keys.first { k in
            guard let (a, w) = window(of: k), a.name == frontmost, w.visible, let n = node(k) else { return false }
            return isShown(n, in: w)
        }
    }

    public var isSpotlightOpen: Bool { spotlight != nil }

    func processDue() {
        let now = clock.nowNs()
        while let i = pending.firstIndex(where: { $0.dueNs <= now }) {
            let item = pending.remove(at: i)
            for e in item.effects { applyOne(e) }
        }
    }

    func mutate(_ rect: CGRect) { mutations.append((clock.nowNs(), rect)) }

    // MARK: Test & benchmark helpers

    /// Opens a window programmatically (unexpected-dialog injection).
    public func inject(_ effects: [SimEffect]) { for e in effects { applyOne(e) } }

    public func addWindow(_ w: SimWindow, to appName: String) {
        guard let a = app(appName) else { return }
        Self.expandPopups(w.nodes)
        Self.link(w.nodes, parent: nil)
        a.windows.append(w)
        mutate(w.frame)
    }

    /// Lets in-flight application effects land (up to `maxMs` of real time) before judging a run.
    public func drainPending(maxMs: Double = 3000) async {
        let end = clock.nowNs() + Durations.ns(ms: maxMs)
        while !pending.isEmpty && clock.nowNs() < end {
            try? await Task.sleep(nanoseconds: 10_000_000)
            processDue()
        }
    }

    public func check(_ c: SimCheck) -> Bool {
        processDue()
        switch c {
        case .value(let k, let v): return node(k)?.value == v
        case .valueContains(let k, let v): return node(k)?.value?.localizedCaseInsensitiveContains(v) == true
        case .selected(let k, let b): return node(k)?.selected == b
        case .visible(let k, let b): return (node(k)?.visible ?? false) == b
        case .windowVisible(let ak, let wk, let b): return (app(ak)?.windows.first { $0.key == wk }?.visible ?? false) == b
        case .frontmost(let a): return frontmost.caseInsensitiveCompare(a) == .orderedSame
        case .loggedOnce(let s): return log.filter { $0 == s }.count == 1
        case .logContains(let s): return log.contains { $0.contains(s) }
        case .logLacks(let s): return !log.contains { $0.contains(s) }
        case .parentIs(let k, let p): return node(k)?.parent?.key == p
        }
    }
}

/// Objective postconditions evaluated against simulator ground truth (not the agent's view).
public enum SimCheck: Codable, Sendable, Hashable {
    case value(String, String)
    case valueContains(String, String)
    case selected(String, Bool)
    case visible(String, Bool)
    case windowVisible(app: String, window: String, Bool)
    case frontmost(String)
    /// A fresh event in this isolated session, exactly once. Substrings do not count.
    case loggedOnce(String)
    case logContains(String)
    case logLacks(String)
    case parentIs(String, String)
}
