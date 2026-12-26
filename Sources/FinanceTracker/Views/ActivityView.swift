import FinanceCore
import SwiftUI

struct ActivityView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var selection: LedgerTransaction.ID?
    @State private var showInspector = false

    var body: some View {
        @Bindable var model = model
        let store = model.store
        let filter = model.activityFilter
        let transactions = store.transactions(.init(accountID: filter.accountID, text: query, category: filter.category, since: filter.since, limit: 3000))
        let days = Dictionary(grouping: transactions, by: \.day).sorted { $0.key > $1.key }
        let accountNames = Dictionary(uniqueKeysWithValues: store.ledger.accounts.map { ($0.id, $0.name) })

        List(selection: $selection) {
            ForEach(days, id: \.key) { day, items in
                Section {
                    ForEach(items) { t in
                        TransactionRow(transaction: t, accountName: filter.accountID == nil ? accountNames[t.accountID] : nil,
                                       pair: t.matchedTransactionID.flatMap(store.transaction),
                                       pairAccountName: t.matchedTransactionID.flatMap(store.transaction).flatMap { store.account($0.accountID)?.name })
                            .tag(t.id)
                    }
                } header: {
                    HStack {
                        Text(day.friendly)
                        Spacer()
                        let net = items.reduce(Decimal(0)) { $0 + $1.amount }
                        Text(net.money()).monospacedDigit().foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .top, spacing: 0) {
            if !filter.isEmpty { FilterChips().padding(.horizontal, 16).padding(.vertical, 8) }
        }
        .overlay {
            if transactions.isEmpty {
                ContentUnavailableView(query.isEmpty ? "No Transactions" : "No Results",
                                       systemImage: query.isEmpty ? "tray" : "magnifyingglass",
                                       description: Text(query.isEmpty ? "Link an account or import a statement to see activity here." : "Try a different search."))
            }
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Merchants, people, notes")
        .inspector(isPresented: $showInspector) {
            Group {
                if let id = selection, let t = store.transaction(id) {
                    TransactionInspector(transaction: t)
                } else {
                    ContentUnavailableView("Select a Transaction", systemImage: "cursorarrow.click.2")
                }
            }
            .inspectorColumnWidth(min: 280, ideal: 330, max: 440)
        }
        .onChange(of: selection) { _, id in
            if id != nil && !showInspector { withMotion { showInspector = true } }
        }
        #if DEBUG
        .onAppear { if Demo.inspect { selection = transactions.first?.id } }
        #endif
        .toolbar {
            // Its own glass group, so it doesn't read as part of Lock.
            ToolbarSpacer(.fixed)
            ToolbarItem {
                Button("Details", systemImage: "sidebar.trailing") { withMotion { showInspector.toggle() } }
                    .help("Show or hide transaction details")
            }
        }
        .navigationTitle("Activity")
    }
}

/// Shows how you got here (from an account or category on Overview); click to widen back out.
private struct FilterChips: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let f = model.activityFilter
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                if let id = f.accountID, let a = model.store.account(id) {
                    chip(a.displayName, symbol: "building.columns") { model.activityFilter.accountID = nil }
                }
                if let c = f.category {
                    chip(CategoryStyle.of(c).name, symbol: CategoryStyle.of(c).symbol) { model.activityFilter.category = nil }
                }
                if let since = f.since {
                    chip("Since \(since.friendly)", symbol: "calendar") { model.activityFilter.since = nil }
                }
                Spacer()
            }
        }
    }

    private func chip(_ title: String, symbol: String, clear: @escaping () -> Void) -> some View {
        Button {
            withMotion { clear() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                Text(title)
                Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
            }
            .font(.callout)
        }
        .buttonStyle(.glass)
        .transition(.scale(scale: 0.8).combined(with: .opacity))
    }
}

struct TransactionInspector: View {
    @Environment(AppModel.self) private var model
    var transaction: LedgerTransaction
    @State private var note = ""
    @State private var showDetails = false
    @State private var showAllItems = false

    var body: some View {
        let style = CategoryStyle.of(transaction.category)
        let store = model.store
        let account = store.account(transaction.accountID)
        let pair = transaction.matchedTransactionID.flatMap(store.transaction)

        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    GlyphDisc(symbol: style.symbol, tint: style.color, size: 46)
                    Text(transaction.title).font(.title2.weight(.semibold)).textSelection(.enabled)
                    RollingAmount(value: transaction.amount, currency: transaction.currency,
                                  font: .system(size: 34, weight: .semibold, design: .rounded), colorBySign: true)
                }

                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 8) {
                    row("Date", transaction.day.friendly + (transaction.pending ? " · pending" : ""))
                    row("Account", account.map { "\($0.displayName)" } ?? "—")
                    row("Category", style.name)
                    if let who = transaction.counterparty { row(transaction.amount < 0 ? "Paid to" : "From", who) }
                }
                .font(.callout)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Note").font(.caption).foregroundStyle(.secondary)
                    TextField("What was this for?", text: $note, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...5)
                        .padding(10)
                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .onSubmit(saveNote)
                }

                if let order = transaction.orderID.flatMap(store.order) {
                    OrderItemsCard(order: order, showAll: $showAllItems)
                }

                if transaction.amount < 0 {
                    Toggle("Count in spending", isOn: Binding(
                        get: { !transaction.excludeFromSpending },
                        set: { counts in model.mutate { $0.updateTransaction(transaction.id) { $0.excludeFromSpending = !counts } } }
                    ))
                    .toggleStyle(.switch)
                }

                if let pair {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Paired transaction", systemImage: "link").font(.caption).foregroundStyle(.secondary)
                        Text("\(pair.title) · \(store.account(pair.accountID)?.name ?? "") · \(pair.amount.money())")
                            .font(.callout)
                        Text(transaction.excludeFromSpending
                             ? "Counted once, on the Venmo/PayPal side, which knows who it was for."
                             : "This one counts toward spending; its bank/card twin doesn’t.")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(12)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                DisclosureGroup("More details", isExpanded: $showDetails) {
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 6) {
                        row("Original", transaction.description)
                        if let d = transaction.categoryDetail { row("Detail", d) }
                        if let c = transaction.paymentChannel { row("Channel", c) }
                        row("ID", transaction.externalID)
                    }
                    .font(.caption)
                    .textSelection(.enabled)
                    .padding(.top, 6)
                }
                .font(.callout)
            }
            .padding(20)
        }
        .onAppear { note = transaction.note ?? "" }
        .onChange(of: transaction.id) { previousID, _ in
            commit(note, to: previousID) // don't lose a note typed just before switching
            noteTask?.cancel()
            note = transaction.note ?? ""
        }
        .onDisappear(perform: saveNote)
        .onChange(of: note) { saveNoteDebounced() }
    }

    @ViewBuilder
    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value).lineLimit(3)
        }
    }

    @State private var noteTask: Task<Void, Never>?

    private func saveNoteDebounced() {
        noteTask?.cancel()
        noteTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { saveNote() }
        }
    }

    private func saveNote() {
        commit(note, to: transaction.id)
    }

    private func commit(_ text: String, to id: UUID) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != (model.store.transaction(id)?.note ?? "") else { return }
        model.mutate { $0.updateTransaction(id) { $0.note = trimmed.isEmpty ? nil : trimmed } }
    }
}

/// What this charge actually bought. Shows four items; the rest are one click away.
private struct OrderItemsCard: View {
    var order: Order
    @Binding var showAll: Bool

    var body: some View {
        let items = order.items.filter { $0.title != "Other item" }
        let hidden = order.items.count - items.count
        VStack(alignment: .leading, spacing: 8) {
            Label("\(order.retailer.name) order \(order.orderNumber)", systemImage: "shippingbox.fill")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(Array((showAll ? items : Array(items.prefix(4))).enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline) {
                    Text(item.quantity > 1 ? "\(item.quantity)× \(item.title)" : item.title)
                        .lineLimit(showAll ? 3 : 1)
                    Spacer(minLength: 8)
                    if let price = item.price { Text(price.money()).monospacedDigit().foregroundStyle(.secondary) }
                }
                .font(.callout)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if items.count > 4 {
                Button(showAll ? "Show fewer" : "Show all \(items.count) items") { withMotion { showAll.toggle() } }
                    .buttonStyle(.plain).foregroundStyle(.tint).font(.callout)
            } else if hidden > 0 {
                Text("+ \(hidden) more item\(hidden == 1 ? "" : "s") (import Amazon order history for the full list)")
                    .font(.caption).foregroundStyle(.tertiary)
            }
            if order.expectedCharges.count > 1 {
                Text("Charged in \(order.expectedCharges.count) shipments · order total \((order.total ?? 0).money())")
                    .font(.caption).foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
