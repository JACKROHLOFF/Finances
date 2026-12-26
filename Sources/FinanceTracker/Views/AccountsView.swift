import FinanceCore
import SwiftUI

/// Every connection and its accounts. Management controls stay out of sight until you hover.
struct AccountsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.store
        List {
            ForEach(store.ledger.connections) { connection in
                Section {
                    ForEach(store.ledger.accounts.filter { $0.connectionID == connection.id }) { account in
                        ManagedAccountRow(account: account, isManual: connection.source == .manual)
                    }
                } header: {
                    ConnectionHeader(connection: connection)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .overlay {
            if store.ledger.connections.isEmpty {
                ContentUnavailableView {
                    Label("No Accounts Yet", systemImage: "building.columns")
                } description: {
                    Text("Link banks and cards with Plaid, import Venmo or PayPal statements, or add an account by hand.")
                } actions: {
                    AddMenu()
                }
            }
        }
        .navigationTitle("Accounts")
    }
}

private struct ConnectionHeader: View {
    @Environment(AppModel.self) private var model
    var connection: Connection
    @State private var confirmRemove = false

    var body: some View {
        HStack(spacing: 10) {
            Text(connection.institutionName).font(.headline).foregroundStyle(.primary)
            statusBadge
            Spacer()
            Text("Updated \(connection.lastSyncedAt.relative)").font(.caption).foregroundStyle(.secondary)
            if connection.status == .needsReauth {
                Button("Reconnect") { Task { await model.linkWithPlaid(reconnect: connection) } }
                    .buttonStyle(.glassProminent).tint(.orange).controlSize(.small)
            }
            Menu {
                if connection.source == .plaid {
                    Button("Reconnect…", systemImage: "arrow.clockwise") { Task { await model.linkWithPlaid(reconnect: connection) } }
                }
                if connection.source == .venmoCSV || connection.source == .paypalCSV {
                    Button("Import Newer Statement…", systemImage: "doc.text") { model.showingImporter = true }
                }
                Divider()
                Button("Remove \(connection.institutionName)…", systemImage: "trash", role: .destructive) { confirmRemove = true }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.vertical, 4)
        .confirmationDialog("Remove \(connection.institutionName)?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { Task { await model.remove(connection) } }
        } message: {
            Text(connection.source == .plaid
                 ? "This disconnects it from Plaid and deletes its accounts and transactions from this Mac."
                 : "This deletes its accounts and transactions from this Mac.")
        }
    }

    @ViewBuilder private var statusBadge: some View {
        let (text, tint): (String, Color) = switch connection.status {
        case .ok: (sourceLabel, .secondary)
        case .needsReauth: ("Sign-in needed", .orange)
        case .error: ("Error", .red)
        }
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(tint.opacity(0.12), in: Capsule())
            .help(connection.statusDetail ?? "")
    }

    private var sourceLabel: String {
        switch connection.source {
        case .plaid: "Plaid"
        case .venmoCSV, .paypalCSV: "Statement import"
        case .manual: "Manual"
        }
    }
}

private struct ManagedAccountRow: View {
    @Environment(AppModel.self) private var model
    var account: Account
    var isManual: Bool
    @State private var hovering = false
    @State private var editing = false
    @State private var newBalance: Decimal?

    var body: some View {
        HStack(spacing: 12) {
            GlyphDisc(symbol: Bucket.of(account).symbol, tint: Bucket.of(account).tint, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(account.displayName)
                Text([account.subtypeLabel, account.officialName].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            HStack(spacing: 6) {
                if isManual {
                    Button("Edit balance", systemImage: "pencil") {
                        newBalance = account.currentBalance
                        editing = true
                    }
                }
                Button(account.hidden ? "Show in totals" : "Hide from totals", systemImage: account.hidden ? "eye.slash" : "eye") {
                    withMotion { model.mutate { $0.updateAccount(account.id) { $0.hidden.toggle() } } }
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .opacity(hovering || account.hidden ? 1 : 0)
            .motion(Motion.touch, value: hovering)

            Text((account.currentBalance ?? 0).money(account.currency))
                .monospacedDigit()
                .contentTransition(.numericText(value: (account.currentBalance ?? 0).doubleValue))
                .frame(minWidth: 110, alignment: .trailing)
        }
        .opacity(account.hidden ? 0.5 : 1)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { model.showActivity(.init(accountID: account.id)) }
        .popover(isPresented: $editing, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Balance for \(account.name)").font(.headline)
                TextField("Balance", value: $newBalance, format: .currency(code: account.currency))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                    .onSubmit(saveBalance)
                HStack {
                    Spacer()
                    Button("Save", action: saveBalance).buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
        }
    }

    private func saveBalance() {
        if let newBalance { withMotion(Motion.settle) { model.mutate { $0.setBalance(account.id, newBalance) } } }
        editing = false
    }
}
