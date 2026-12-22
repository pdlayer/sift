import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationService.shared.setup()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let incoming = urls
        Task { @MainActor in
            incoming.forEach { AppStore.shared.handleIncoming($0) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
struct SiftApp: App {
    @Environment(\.openWindow) private var openWindow
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = AppStore.shared
    @StateObject private var settings = AppSettings.shared

    var body: some Scene {
        WindowGroup("Sift", id: "main") {
            ContentView()
                .environmentObject(store)
                .environmentObject(settings)
        }
        .defaultSize(width: 900, height: 600)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(L("about.menu")) {
                    openWindow(id: "about")
                }
            }

            CommandGroup(replacing: .newItem) {
                Button(L("header.add_magnet")) {
                    NotificationCenter.default.post(name: .siftAddMagnet, object: nil)
                }
                .keyboardShortcut("n", modifiers: .command)

                Button(L("header.open_file")) {
                    NotificationCenter.default.post(name: .siftOpenFile, object: nil)
                }
                .keyboardShortcut("o", modifiers: .command)
            }

            CommandMenu(L("menu.torrents")) {
                Button(L("menu.pause_all")) {
                    NotificationCenter.default.post(name: .siftPauseAll, object: nil)
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])

                Button(L("menu.resume_all")) {
                    NotificationCenter.default.post(name: .siftResumeAll, object: nil)
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            }
        }

        MenuBarExtra {
            MenuBarMenu()
                .environmentObject(store)
                .environmentObject(settings)
        } label: {
            MenuBarLabel()
                .environmentObject(store)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView()
                .environmentObject(store)
                .environmentObject(settings)
        }

        Window(L("about.title"), id: "about") {
            AboutView()
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
    }
}

extension Notification.Name {
    static let siftAddMagnet = Notification.Name("sift.addMagnet")
    static let siftOpenFile = Notification.Name("sift.openFile")
    static let siftPauseAll = Notification.Name("sift.pauseAll")
    static let siftResumeAll = Notification.Name("sift.resumeAll")
    static let siftShowMain = Notification.Name("sift.showMain")
}
