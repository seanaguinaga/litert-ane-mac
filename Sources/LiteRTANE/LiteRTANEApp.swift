import SwiftUI
import AppKit

@main
struct LiteRTANEApp: App {
    @State private var manager = ANEEnvironmentManager()
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView(manager: manager)
                .frame(minWidth: 920, minHeight: 660)
                .onAppear {
                    let envManager = manager
                    appDelegate.onWillTerminate = { [weak envManager] in
                        envManager?.shutdownAll()
                    }
                }
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 1040, height: 740)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var onWillTerminate: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        onWillTerminate?()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
