import Foundation

/// Retailers whose orders we attach to card charges.
public enum Retailer: String, Codable, Sendable, CaseIterable {
    case amazon, target, walmart

    public var name: String {
        switch self {
        case .amazon: "Amazon"
        case .target: "Target"
        case .walmart: "Walmart"
        }
    }

    /// How the retailer shows up on a bank/card statement.
    public var statementNeedles: [String] {
        switch self {
        case .amazon: ["AMAZON", "AMZN"]
        case .target: ["TARGET"]
        case .walmart: ["WALMART", "WAL-MART", "WM SUPERCENTER", "WMT"]
        }
    }
}

/// Senders the Gmail receipts sync reads from.
public enum ReceiptSender: String, Codable, Sendable, CaseIterable {
    case amazon, target, walmart, venmo, paypal

    public var name: String {
        switch self {
        case .amazon: "Amazon"
        case .target: "Target"
        case .walmart: "Walmart"
        case .venmo: "Venmo"
        case .paypal: "PayPal"
        }
    }

    public var domain: String {
        switch self {
        case .amazon: "amazon.com"
        case .target: "target.com"
        case .walmart: "walmart.com"
        case .venmo: "venmo.com"
        case .paypal: "paypal.com"
        }
    }
}

public struct OrderItem: Codable, Hashable, Sendable {
    public var title: String
    public var quantity: Int
    public var price: Decimal?

    public init(title: String, quantity: Int = 1, price: Decimal? = nil) {
        self.title = title
        self.quantity = quantity
        self.price = price
    }
}

public struct Order: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var retailer: Retailer
    public var orderNumber: String
    public var day: Day
    public var total: Decimal?
    public var items: [OrderItem]
    /// Amounts the card is expected to be charged. Amazon charges per shipment, so one order
    /// can have several; otherwise it's just the total.
    public var charges: [Decimal]
    public var paymentHint: String?
    /// Card/bank transactions matched to this order.
    public var matchedTransactionIDs: [UUID] = []

    public var expectedCharges: [Decimal] {
        charges.isEmpty ? (total.map { [$0] } ?? []) : charges
    }
}

/// An order as read from an email or export, before merging.
public struct ParsedOrder: Sendable, Equatable {
    public var retailer: Retailer
    public var orderNumber: String
    public var day: Day
    public var total: Decimal?
    public var items: [OrderItem]
    public var charges: [Decimal]
    public var paymentHint: String?

    public init(retailer: Retailer, orderNumber: String, day: Day, total: Decimal? = nil, items: [OrderItem] = [], charges: [Decimal] = [], paymentHint: String? = nil) {
        self.retailer = retailer
        self.orderNumber = orderNumber
        self.day = day
        self.total = total
        self.items = items
        self.charges = charges
        self.paymentHint = paymentHint
    }
}

/// A Venmo or PayPal payment read from a notification email.
public struct ParsedWalletPayment: Sendable, Equatable {
    public enum Service: String, Sendable { case venmo, paypal }
    public var service: Service
    /// The service's own transaction ID when the email has one (so statement imports de-duplicate),
    /// otherwise derived from the email.
    public var externalID: String
    public var day: Day
    /// Negative = you paid; positive = you received.
    public var amount: Decimal
    public var counterparty: String?
    public var note: String?
    public var fundedExternally: Bool
}

public extension FinanceStore {
    // MARK: Orders

    /// Inserts or merges an order (same retailer + order number). Emails arrive piecemeal:
    /// the confirmation has the items, each shipment email adds a charge.
    @discardableResult
    func upsertOrder(_ p: ParsedOrder) -> UUID {
        mutateLedger { ledger in
            if let i = ledger.orders.firstIndex(where: { $0.retailer == p.retailer && $0.orderNumber == p.orderNumber }) {
                var o = ledger.orders[i]
                if o.total == nil { o.total = p.total }
                if p.items.count > o.items.count { o.items = p.items }
                for c in p.charges where !o.charges.contains(c) { o.charges.append(c) }
                if o.paymentHint == nil { o.paymentHint = p.paymentHint }
                if p.day < o.day { o.day = p.day }
                ledger.orders[i] = o
                return o.id
            }
            let o = Order(retailer: p.retailer, orderNumber: p.orderNumber, day: p.day, total: p.total,
                          items: p.items, charges: p.charges, paymentHint: p.paymentHint)
            ledger.orders.append(o)
            return o.id
        }
    }

    func order(_ id: UUID) -> Order? { ledger.orders.first { $0.id == id } }

    /// Links each order's expected charges to card/bank transactions: same amount to the cent,
    /// charged 1 day before to 14 days after the order (Amazon bills at shipment), and the
    /// statement text names the retailer. Each charge links to one order, taking the nearest
    /// date when several fit. Returns how many new links were made.
    @discardableResult
    func matchOrders() -> Int {
        mutateLedger { ledger in
            let kinds = Dictionary(uniqueKeysWithValues: ledger.accounts.map { ($0.id, $0.kind) })
            let liveIDs = Set(ledger.transactions.map(\.id))
            var matched = 0
            // Oldest orders first, so a later order with the same amount can't take an earlier one's charge.
            let oldestFirst = ledger.orders.indices.sorted { a, b in
                ledger.orders[a].day != ledger.orders[b].day ? ledger.orders[a].day < ledger.orders[b].day : a < b
            }
            for o in oldestFirst {
                var order = ledger.orders[o]
                // Charges that were replaced (pending → posted) no longer count as matched.
                order.matchedTransactionIDs.removeAll { !liveIDs.contains($0) }
                var remaining = order.expectedCharges
                for id in order.matchedTransactionIDs {
                    if let t = ledger.transactions.first(where: { $0.id == id }), let k = remaining.firstIndex(of: -t.amount) {
                        remaining.remove(at: k)
                    }
                }
                let lo = Days.adding(-1, to: order.day), hi = Days.adding(14, to: order.day)
                for charge in remaining {
                    let candidates = ledger.transactions.indices.filter { i in
                        let t = ledger.transactions[i]
                        guard t.orderID == nil, t.amount == -charge, t.day >= lo, t.day <= hi,
                              let kind = kinds[t.accountID], kind == .credit || kind == .depository else { return false }
                        let text = (t.description + " " + (t.merchantName ?? "")).uppercased()
                        return order.retailer.statementNeedles.contains { text.contains($0) }
                    }
                    guard let t = candidates.min(by: { a, b in
                        abs(dayDistance(ledger.transactions[a].day, order.day)) < abs(dayDistance(ledger.transactions[b].day, order.day))
                    }) else { continue }
                    ledger.transactions[t].orderID = order.id
                    if ledger.transactions[t].note == nil {
                        ledger.transactions[t].note = order.items.first.map { item in
                            order.items.count > 1 ? "\(item.title) + \(order.items.count - 1) more" : item.title
                        }
                    }
                    order.matchedTransactionIDs.append(ledger.transactions[t].id)
                    matched += 1
                }
                ledger.orders[o] = order
            }
            return matched
        }
    }

    // MARK: Wallet payments from email

    /// Adds a Venmo/PayPal payment read from an email to that wallet's account (creating it if
    /// needed). Skips it if a statement import already has the same payment.
    @discardableResult
    func addWalletPayment(_ p: ParsedWalletPayment) -> Bool {
        let subtype = p.service.rawValue
        let accountID: UUID
        if let existing = ledger.accounts.first(where: { $0.kind == .wallet && $0.subtype == subtype }) {
            accountID = existing.id
        } else {
            let source: ConnectionSource = p.service == .venmo ? .venmoCSV : .paypalCSV
            let c = addConnection(Connection(source: source, institutionName: p.service == .venmo ? "Venmo" : "PayPal"))
            accountID = upsertAccount(connectionID: c.id, AccountUpdate(
                externalID: p.service == .venmo ? "venmo" : "paypal-USD",
                name: p.service == .venmo ? "Venmo" : "PayPal Balance",
                kind: .wallet, subtype: subtype, currentBalance: nil, balanceAsOf: .distantPast))
        }
        // Already have it (same ID, or a statement row with the same day/amount/person)?
        let duplicate = ledger.transactions.contains { t in
            t.accountID == accountID && (t.externalID == p.externalID
                || (t.amount == p.amount && abs(dayDistance(t.day, p.day)) <= 1
                    && (p.counterparty == nil || t.counterparty?.localizedCaseInsensitiveCompare(p.counterparty!) == .orderedSame)))
        }
        guard !duplicate else { return false }
        var t = ImportedTransaction(externalID: p.externalID, day: p.day, description: p.note ?? (p.amount < 0 ? "Payment" : "Payment received"),
                                    counterparty: p.counterparty, amount: p.amount)
        t.category = "PEER_TO_PEER"
        t.paymentChannel = p.service.rawValue
        t.fundedExternally = p.fundedExternally
        t.note = p.fundedExternally ? "Paid from linked bank/card" : nil
        if p.service == .paypal { t.category = nil; t.merchantName = p.amount < 0 ? p.counterparty : nil }
        upsertTransaction(accountID: accountID, t)
        return true
    }

    /// After a statement import, drop email-derived rows that the statement now covers.
    func dropEmailRowsCoveredByStatement(accountID: UUID) {
        let statementRows = ledger.transactions.filter { $0.accountID == accountID && !$0.externalID.hasPrefix("email:") }
        let covered = Set(ledger.transactions.filter { t in
            t.accountID == accountID && t.externalID.hasPrefix("email:") && statementRows.contains { s in
                s.amount == t.amount && abs(dayDistance(s.day, t.day)) <= 1
                    && (t.counterparty == nil || s.counterparty?.localizedCaseInsensitiveCompare(t.counterparty!) == .orderedSame)
            }
        }.map(\.id))
        guard !covered.isEmpty else { return }
        mutateLedger { $0.transactions.removeAll { covered.contains($0.id) } }
    }
}

func dayDistance(_ a: Day, _ b: Day) -> Int {
    guard let da = Days.date(a), let db = Days.date(b) else { return .max / 2 }
    return Int((da.timeIntervalSince(db) / 86_400).rounded())
}
