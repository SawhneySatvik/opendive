import SwiftUI
import OpenDiveCore
import OpenDiveMac

@main
struct OpenDiveMain: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarView().environment(model)
        } label: {
            MenuBarIcon().environment(model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView().environment(model)
        }

        Window("Practice Desktop", id: "sandbox") {
            SandboxView().environment(model)
        }
        .defaultSize(width: 1100, height: 760)

        Window("Research Inspector", id: "inspector") {
            InspectorView().environment(model)
        }
        .defaultSize(width: 1000, height: 660)

        Window("Welcome to OpenDive", id: "welcome") {
            OnboardingView().environment(model)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if let dir = CommandLine.arguments.first(where: { $0.hasPrefix("--snapshot=") })?.dropFirst(11) {
            MainActor.assumeIsolated { Snapshots.run(to: URL(fileURLWithPath: String(dir))) }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { OverlayController.shared.rebuild() }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppModel.shared.stop(reason: "OpenDive quit") }
    }
}
