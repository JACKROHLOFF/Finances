import AppKit
import FinanceCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralSettings() }
            Tab("Plaid", systemImage: "building.columns") { PlaidSettings() }
            Tab("Auto Sync", systemImage: "arrow.triangle.2.circlepath") { AutoSyncSettings() }
            Tab("Security", systemImage: "lock.shield") { SecuritySettings() }
        }
        .frame(width: 520)
        .scenePadding()
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Picker("Lock after", selection: $model.autoLockMinutes) {
                Text("5 minutes idle").tag(5)
                Text("15 minutes idle").tag(15)
                Text("30 minutes idle").tag(30)
                Text("1 hour idle").tag(60)
            }
            Toggle("Lock when the Mac sleeps or the screen locks", isOn: $model.lockOnSleep)
            Toggle("Show net worth in the menu bar", isOn: $model.showInMenuBar)
            LabeledContent("Data") {
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([model.vault.directory])
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct UnlockFirst: View {
    var body: some View {
        ContentUnavailableView("Unlock to Change", systemImage: "lock.fill",
                               description: Text("These settings are stored inside your encrypted vault."))
            .frame(height: 220)
    }
}

private struct PlaidSettings: View {
    @Environment(AppModel.self) private var model
    @State private var environment: PlaidEnvironment = .sandbox
    @State private var clientID = ""
    @State private var secret = ""
    @State private var realtime = false
    @State private var loaded = false

    var body: some View {
        if model.phase != .unlocked {
            UnlockFirst()
        } else {
            Form {
                Section {
                    Picker("Environment", selection: $environment) {
                        Text("Sandbox — test data").tag(PlaidEnvironment.sandbox)
                        Text("Production — your real accounts").tag(PlaidEnvironment.production)
                    }
                    TextField("Client ID", text: $clientID)
                    SecureField("Secret", text: $secret, prompt: Text(model.store.settings.plaidSecret == nil ? "Secret for this environment" : "Saved — type to replace"))
                } footer: {
                    HStack {
                        Text("Keys are stored only inside your encrypted vault.")
                        Spacer()
                        Link("Plaid Dashboard", destination: URL(string: "https://dashboard.plaid.com/developers/keys")!)
                    }
                    .font(.caption)
                }
                Section {
                    Toggle("Real-time balances on every sync", isOn: $realtime)
                } footer: {
                    Text("Off: Plaid’s cached balances (free, refreshed about daily). On: a live balance check each sync, which Plaid bills per call.")
                        .font(.caption)
                }
                HStack {
                    Spacer()
                    Button("Save") {
                        model.mutate { store in
                            store.settings.plaidEnvironment = environment
                            store.settings.plaidClientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !secret.isEmpty { store.settings.plaidSecret = secret.trimmingCharacters(in: .whitespacesAndNewlines) }
                            store.settings.realtimeBalances = realtime
                        }
                        secret = ""
                        model.flash("Plaid settings saved.", .success)
                    }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .formStyle(.grouped)
            .onAppear(perform: load)
        }
    }

    private func load() {
        guard !loaded else { return }
        let s = model.store.settings
        environment = s.plaidEnvironment
        clientID = s.plaidClientID ?? ""
        realtime = s.realtimeBalances
        loaded = true
    }
}

private struct SecuritySettings: View {
    @Environment(AppModel.self) private var model
    @State private var newCode: String?
    @State private var confirmRotate = false
    @State private var revealed = false

    var body: some View {
        if model.phase != .unlocked {
            UnlockFirst()
        } else {
            let keys = (try? model.vault.header().deviceKeys) ?? []
            let thisMac = model.vault.hasDeviceKeyOnThisMac()
            Form {
                Section("Touch ID") {
                    LabeledContent("This Mac") {
                        if thisMac {
                            Label("On", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else {
                            Button("Turn On Touch ID") { Task { await model.turnOnTouchIDForThisMac() } }
                                .buttonStyle(.glassProminent)
                        }
                    }
                    ForEach(keys) { key in
                        LabeledContent(key.label, value: "Added \(key.createdAt.formatted(date: .abbreviated, time: .omitted))")
                    }
                }
                Section {
                    if let newCode {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(newCode)
                                .font(.system(.title3, design: .monospaced))
                                .textSelection(.enabled)
                                .blur(radius: revealed ? 0 : 8)
                                .onTapGesture { withMotion { revealed = true } }
                            HStack {
                                Button(revealed ? "Copy" : "Reveal") {
                                    if revealed {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(newCode, forType: .string)
                                    } else {
                                        withMotion { revealed = true }
                                    }
                                }
                                Spacer()
                                Button("Done") { withMotion { self.newCode = nil; revealed = false } }
                            }
                        }
                        .transition(.blurReplace)
                    } else {
                        LabeledContent("Recovery code") {
                            Button("Create New Code…") { confirmRotate = true }
                        }
                    }
                } header: {
                    Text("Recovery")
                } footer: {
                    Text("Your recovery code unlocks the vault on any Mac. Creating a new one makes the old one stop working.")
                        .font(.caption)
                }
            }
            .formStyle(.grouped)
            .confirmationDialog("Create a new recovery code?", isPresented: $confirmRotate) {
                Button("Create New Code") {
                    Task {
                        if let code = await model.newRecoveryCode() { withMotion { newCode = code } }
                    }
                }
            } message: {
                Text("Your current recovery code will stop working.")
            }
        }
    }
}

/// Receipts from Gmail + a watched Downloads folder. Setup detail appears only when you start setting up.
private struct AutoSyncSettings: View {
    @Environment(AppModel.self) private var model
    @State private var clientID = ""
    @State private var showSetup = false

    var body: some View {
        if model.phase != .unlocked {
            UnlockFirst()
        } else {
            let settings = model.store.settings
            Form {
                Section {
                    LabeledContent {
                        if let name = model.watchedFolderName {
                            HStack {
                                Text(name).foregroundStyle(.secondary)
                                Button("Stop") { model.stopWatchingFolder() }
                            }
                        } else {
                            Button("Choose Folder…") { model.chooseWatchedFolder() }
                                .buttonStyle(.glassProminent)
                        }
                    } label: {
                        Label("Watch Downloads", systemImage: "folder.badge.gearshape")
                    }
                } header: {
                    Text("Statements & exports")
                } footer: {
                    Text("Venmo statements, PayPal activity downloads, and Amazon order history (Request Your Data) import on their own as soon as they land. Other CSV files are checked for those formats and skipped; nothing else is opened.")
                        .font(.caption)
                }

                Section {
                    if settings.gmailConnected {
                        LabeledContent {
                            HStack {
                                if model.isSyncingReceipts { ProgressView().controlSize(.small) }
                                Button("Sync Now") { Task { await model.syncReceipts(quiet: false) } }
                                    .disabled(model.isSyncingReceipts)
                                Button("Disconnect", role: .destructive) { model.disconnectGmail() }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Label(settings.gmailAccount ?? "Gmail", systemImage: "envelope.badge.shield.half.filled")
                                Text("Last checked \(settings.gmailLastSyncAt.relative)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        ForEach(ReceiptSender.allCases, id: \.self) { sender in
                            Toggle(sender.name, isOn: Binding(
                                get: { model.store.settings.receiptsEnabled(sender) },
                                set: { on in
                                    model.mutate { store in
                                        var enabled = Set(store.settings.receiptSources ?? ReceiptSender.allCases.map(\.rawValue))
                                        if on { enabled.insert(sender.rawValue) } else { enabled.remove(sender.rawValue) }
                                        store.settings.receiptSources = Array(enabled)
                                    }
                                }
                            ))
                        }
                    } else {
                        LabeledContent {
                            Button(showSetup ? "Hide Setup" : "Set Up…") { withMotion { showSetup.toggle() } }
                        } label: {
                            Label("Gmail receipts", systemImage: "envelope.badge.shield.half.filled")
                        }
                        if showSetup {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Uses your own Google sign-in, read-only. Nothing is sent anywhere but Google; emails are parsed on this Mac and only the order and payment details are kept.")
                                    .font(.callout)
                                Text("""
                                1. At console.cloud.google.com, create a project and enable the **Gmail API**.
                                2. OAuth consent screen: External, add yourself as a test user, then **Publish app** (otherwise Google signs you out every 7 days).
                                3. Credentials → Create OAuth client ID → type **iOS**, bundle ID **\(Bundle.main.bundleIdentifier ?? "io.github.jackrohloff.finances.alpha")**.
                                4. Paste the client ID below.
                                """)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                TextField("Client ID", text: $clientID, prompt: Text("1234-abc.apps.googleusercontent.com"))
                                HStack {
                                    Link("Open Google Cloud Console", destination: URL(string: "https://console.cloud.google.com/apis/credentials")!)
                                    Spacer()
                                    Button("Connect Gmail") { Task { await model.connectGmail(clientID: clientID) } }
                                        .buttonStyle(.glassProminent)
                                        .disabled(!clientID.hasSuffix(".apps.googleusercontent.com"))
                                }
                            }
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                } header: {
                    Text("Receipts")
                } footer: {
                    Text("Amazon, Target, and Walmart orders are matched to the card charge they paid for, so you see what you bought. Venmo and PayPal payment emails fill in between statements. Promotions are never read.")
                        .font(.caption)
                }
            }
            .formStyle(.grouped)
            .onAppear { clientID = model.store.settings.gmailClientID ?? "" }
        }
    }
}
