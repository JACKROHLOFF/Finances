import FinanceCore
import SwiftUI

@main
struct FinanceTrackerApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup("Finances", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 820, minHeight: 560)
                .onAppear { model.start() }
        }
        .defaultSize(width: 1180, height: 800)
        .windowToolbarStyle(.unified)
        .commands {
            // Replaces New Window too: there is one vault, so one window.
            CommandGroup(replacing: .newItem) {
                Button("Import Venmo or PayPal Statement…") { model.showingImporter = true }
                    .keyboardShortcut("i")
                    .disabled(model.phase != .unlocked)
            }
            CommandMenu("Finances") {
                Button("Sync Now") { Task { await model.syncAll() } }
                    .keyboardShortcut("r")
                    .disabled(model.phase != .unlocked)
                Button("Link Bank or Card…") { Task { await model.linkWithPlaid() } }
                    .disabled(model.phase != .unlocked)
                Divider()
                Button("Lock") { model.lock() }
                    .keyboardShortcut("l", modifiers: [.command, .control])
                    .disabled(model.phase != .unlocked)
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }

        MenuBarExtra(isInserted: Binding(get: { model.showInMenuBar }, set: { model.showInMenuBar = $0 })) {
            MenuBarGlance()
                .environment(model)
        } label: {
            Image(systemName: model.phase == .unlocked ? "dollarsign.circle" : "lock.circle")
        }
        .menuBarExtraStyle(.window)
    }
}

/// Glance level of progressive disclosure: the essentials, one click from anywhere.
struct MenuBarGlance: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.phase == .unlocked {
                let store = model.store
                VStack(alignment: .leading, spacing: 2) {
                    Text("Net worth").font(.caption).foregroundStyle(.secondary)
                    RollingAmount(value: store.netWorth.total, font: .title.weight(.semibold))
                }
                ForEach(Bucket.allCases.filter { b in store.ledger.accounts.contains { Bucket.of($0) == b } }) { bucket in
                    let total = store.ledger.accounts.filter { Bucket.of($0) == bucket && !$0.hidden }.reduce(Decimal(0)) { $0 + ($1.currentBalance ?? 0) }
                    HStack {
                        Label(bucket.title, systemImage: bucket.symbol).foregroundStyle(.secondary)
                        Spacer()
                        Text(total.money()).monospacedDigit()
                    }
                }
                Divider()
                HStack {
                    Button("Open") { openMain() }
                    Spacer()
                    Button("Lock", systemImage: "lock.fill") { model.lock() }
                }
                .buttonStyle(.glass)
            } else {
                Label("Finances is locked", systemImage: "lock.fill")
                Button("Open to Unlock") { openMain() }.buttonStyle(.glassProminent)
            }
        }
        .padding(16)
        .frame(width: 280)
    }

    private func openMain() {
        // openWindow always makes another window for a WindowGroup, so reuse the one that's there.
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true && ($0.isVisible || $0.isMiniaturized || NSApp.isHidden) }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
        NSApp.activate()
    }
}
