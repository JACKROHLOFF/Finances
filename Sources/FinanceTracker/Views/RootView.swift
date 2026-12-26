import FinanceCore
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @State private var dropTargeted = false

    var body: some View {
        @Bindable var model = model
        ZStack {
            Backdrop()
            switch model.phase {
            case .launching:
                ProgressView().controlSize(.large)
            case .onboarding:
                OnboardingView()
                    .transition(.blurReplace)
            case .locked:
                LockView()
                    .transition(AnyTransition.asymmetric(insertion: AnyTransition(.blurReplace), removal: AnyTransition.scale(scale: 1.04).combined(with: .opacity)))
            case .unlocked:
                MainView()
                    .transition(AnyTransition.asymmetric(insertion: AnyTransition.scale(scale: 0.98).combined(with: .opacity), removal: AnyTransition(.blurReplace)))
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                ToastView(toast: toast)
                    .id(toast.id)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .onTapGesture { withMotion { model.toast = nil } }
            }
        }
        .overlay {
            if dropTargeted { DropHint().transition(.scale(scale: 0.96).combined(with: .opacity)) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard model.phase == .unlocked else { return false }
            model.importFiles(urls.filter { $0.pathExtension.lowercased() == "csv" })
            return true
        } isTargeted: { targeted in
            withMotion(Motion.touch) { dropTargeted = targeted && model.phase == .unlocked }
        }
        .fileImporter(isPresented: $model.showingImporter, allowedContentTypes: [.commaSeparatedText], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): model.importFiles(urls)
            case .failure(let error): model.show(error)
            }
        }
        // Lock and onboarding have no toolbar; without this the title bar draws as a separate strip
        // above the backdrop instead of letting it run to the top edge.
        .toolbarBackgroundVisibility(model.phase == .unlocked ? .automatic : .hidden, for: .windowToolbar)
        .sheet(isPresented: $model.showingManualAccount) { ManualAccountSheet() }
        .onChange(of: model.settingsRequest) { openSettings() }
    }
}

/// Appears while a file is dragged over the window: the glass "inhales" to receive it.
private struct DropHint: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 34, weight: .medium))
            Text("Drop a Venmo, PayPal, or Amazon CSV to import").font(.headline)
        }
        .padding(36)
        .glassEffect(.regular.tint(.accentColor.opacity(0.18)), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .allowsHitTesting(false)
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(AppModel.Section.allCases, selection: $model.section) { section in
                Label(section.title, systemImage: section.symbol).tag(section)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
        } detail: {
            Group {
                switch model.section ?? .overview {
                case .overview: OverviewView()
                case .activity: ActivityView()
                case .accounts: AccountsView()
                }
            }
            .background { Backdrop().backgroundExtensionEffect() }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    Task { await model.syncAll() }
                } label: {
                    Label("Sync", systemImage: "arrow.trianglehead.2.clockwise")
                        .symbolEffect(.rotate, isActive: model.isSyncing)
                }
                .help("Sync banks and cards (⌘R)")
                .disabled(model.isSyncing)

                AddMenu()
            }
            ToolbarSpacer(.fixed)
            ToolbarItem(placement: .primaryAction) {
                Button("Lock", systemImage: "lock.fill") { model.lock() }
                    .help("Lock (⌃⌘L)")
            }
        }
        .navigationSubtitle(model.isSyncing ? "Syncing…" : "Updated \(model.store.settings.lastSyncAt.relative)")
    }
}

/// The single "+" — every way to add money sources lives behind it.
struct AddMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            Button("Link Bank, Card, or PayPal…", systemImage: "building.columns") { Task { await model.linkWithPlaid() } }
            Button("Import Venmo or PayPal Statement…", systemImage: "doc.text") { model.showingImporter = true }
            Button("Add Manual Account…", systemImage: "square.and.pencil") { model.showingManualAccount = true }
            Divider()
            Button("Auto Sync Receipts & Downloads…", systemImage: "arrow.triangle.2.circlepath") { model.openSettings() }
            if model.store.settings.plaidConfigured && model.store.settings.plaidEnvironment == .sandbox {
                Divider()
                Button("Add Sandbox Test Bank", systemImage: "testtube.2") { Task { await model.addSandboxBank() } }
            }
        } label: {
            Label("Add", systemImage: "plus")
        }
        .help("Add an account")
    }
}

struct ManualAccountSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var kind: AccountKind = .wallet
    @State private var balance: Decimal?

    var body: some View {
        Form {
            TextField("Name", text: $name, prompt: Text("Cash App, HSA, Wallet cash…"))
            Picker("Type", selection: $kind) {
                Text("Bank account").tag(AccountKind.depository)
                Text("Wallet (Venmo, PayPal, Cash App)").tag(AccountKind.wallet)
                Text("Credit card — amount owed").tag(AccountKind.credit)
                Text("Investment").tag(AccountKind.investment)
                Text("Loan — amount owed").tag(AccountKind.loan)
                Text("Other").tag(AccountKind.other)
            }
            TextField("Balance", value: $balance, format: .currency(code: "USD"))
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Add") {
                    model.addManualAccount(name: name.trimmingCharacters(in: .whitespaces), kind: kind, balance: balance ?? 0)
                    dismiss()
                }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .navigationTitle("Add Manual Account")
    }
}
