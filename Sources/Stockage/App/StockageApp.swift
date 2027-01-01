import AppKit
import StockageCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct StockageApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    init() {
        DiskScanner.disableDatalessMaterialization()
    }

    var body: some Scene {
        Window("Stockage", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 980, minHeight: 640)
                .task { model.start() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    model.appDidBecomeActive()
                }
        }
        .defaultSize(width: 1200, height: 780)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Rechercher les mises à jour…") { model.checkForUpdates() }
                    .disabled(model.updates.isChecking)
            }
            CommandMenu("Aller") {
                Button("Précédent") { model.explorer.goBack() }
                    .keyboardShortcut("[")
                    .disabled(model.section != .explorer || !model.explorer.canGoBack)
                Button("Suivant") { model.explorer.goForward() }
                    .keyboardShortcut("]")
                    .disabled(model.section != .explorer || !model.explorer.canGoForward)
                Button("Dossier parent") { model.explore(model.explorer.parentURL ?? model.explorer.url) }
                    .keyboardShortcut(.upArrow)
                    .disabled(model.explorer.parentURL == nil)
                Divider()
                Button("Départ") { model.explore(model.home) }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                Button("Explorer un dossier…") { model.chooseFolderToExplore() }
                    .keyboardShortcut("o")
            }
            CommandMenu("Analyse") {
                Button("Réanalyser le dossier personnel") { model.scanHome() }
                    .keyboardShortcut("r")
                Divider()
                Button("Rechercher les éléments à nettoyer") { model.analyzeCleanup() }
                    .keyboardShortcut("k", modifiers: [.command, .shift])
                    .disabled(model.cleanup.isCleaning)
                Divider()
                Button("Effacer les relevés…") { model.isConfirmingSnapshotErasure = true }
            }
        }
        Settings {
            SettingsView()
                .environment(model)
        }
    }
}
