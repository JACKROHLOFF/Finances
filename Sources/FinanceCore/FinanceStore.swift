import Foundation
import Observation

/// In-memory ledger with the operations the app needs. Not thread-safe: own it from one actor
/// (the app uses the main actor). Persistence is the Vault's job.
@Observable
public final class FinanceStore {
    public private(set) var ledger: Ledger

    public init(ledger: Ledger = Ledger()) {
        self.ledger = ledger
    }

    /// For extensions in other files (orders, receipts) to change the ledger in one step.
    func mutateLedger<Result>(_ body: (inout Ledger) -> Result) -> Result {
        body(&ledger)
    }

    // MARK: Settings

    public var settings: LedgerSettings {
        get { ledger.settings }
        set { ledger.settings = newValue }
    }

    // MARK: Connections

    @discardableResult
    public func addConnection(_ c: Connection) -> Connection {
        ledger.connections.append(c)
        return c
    }

    public func connection(_ id: UUID) -> Connection? { ledger.connections.first { $0.id == id } }

    public func updateConnection(_ id: UUID, _ change: (inout Connection) -> Void) {
        guard let i = ledger.connections.firstIndex(where: { $0.id == id }) else { return }
        change(&ledger.connections[i])
    }

    /// Removes a connection with all its accounts, snapshots and transactions.
    public func removeConnection(_ id: UUID) {
        let accountIDs = Set(ledger.accounts.filter { $0.connectionID == id }.map(\.id))
        let removedTx = Set(ledger.transactions.filter { accountIDs.contains($0.accountID) }.map(\.id))
        ledger.transactions.removeAll { accountIDs.contains($0.accountID) }
        // Unpair anything that was matched with a removed transaction.
        for i in ledger.transactions.indices where ledger.transactions[i].matchedTransactionID.map(removedTx.contains) == true {
            ledger.transactions[i].matchedTransactionID = nil
            ledger.transactions[i].excludeFromSpending = false
        }
        for i in ledger.orders.indices { ledger.orders[i].matchedTransactionIDs.removeAll(where: removedTx.contains) }
        ledger.snapshots.removeAll { accountIDs.contains($0.accountID) }
        ledger.accounts.removeAll { $0.connectionID == id }
        ledger.connections.removeAll { $0.id == id }
    }

    // MARK: Accounts

    public struct AccountUpdate {
        public var externalID: String
        public var name: String
        public var officialName: String?
        public var mask: String?
        public var kind: AccountKind
        public var subtype: String?
        public var currentBalance: Decimal?
        public var availableBalance: Decimal?
        public var creditLimit: Decimal?
        public var currency: String
        public var balanceAsOf: Date

        public init(externalID: String, name: String, officialName: String? = nil, mask: String? = nil, kind: AccountKind,
                    subtype: String? = nil, currentBalance: Decimal?, availableBalance: Decimal? = nil,
                    creditLimit: Decimal? = nil, currency: String = "USD", balanceAsOf: Date = Date()) {
            self.externalID = externalID; self.name = name; self.officialName = officialName; self.mask = mask
            self.kind = kind; self.subtype = subtype; self.currentBalance = currentBalance
            self.availableBalance = availableBalance; self.creditLimit = creditLimit; self.currency = currency
            self.balanceAsOf = balanceAsOf
        }
    }

    /// Inserts or updates an account. An older balance never overwrites a newer one.
    @discardableResult
    public func upsertAccount(connectionID: UUID, _ u: AccountUpdate) -> UUID {
        let index = ledger.accounts.firstIndex { $0.connectionID == connectionID && $0.externalID == u.externalID }
        var account = index.map { ledger.accounts[$0] } ?? Account(connectionID: connectionID, externalID: u.externalID, name: u.name, kind: u.kind)
        let newer = account.balanceAsOf.map { u.balanceAsOf >= $0 } ?? true
        account.name = u.name
        account.officialName = u.officialName
        account.mask = u.mask
        account.kind = u.kind
        account.subtype = u.subtype
        account.currency = u.currency
        if newer {
            account.currentBalance = u.currentBalance?.rounded()
            account.availableBalance = u.availableBalance?.rounded()
            account.creditLimit = u.creditLimit?.rounded()
            account.balanceAsOf = u.balanceAsOf
            if let current = u.currentBalance {
                recordSnapshot(accountID: account.id, day: Days.day(u.balanceAsOf), current: current.rounded())
            }
        }
        if let index { ledger.accounts[index] = account } else { ledger.accounts.append(account) }
        return account.id
    }

    public func updateAccount(_ id: UUID, _ change: (inout Account) -> Void) {
        guard let i = ledger.accounts.firstIndex(where: { $0.id == id }) else { return }
        change(&ledger.accounts[i])
    }

    /// For manual accounts.
    public func setBalance(_ id: UUID, _ balance: Decimal) {
        updateAccount(id) {
            $0.currentBalance = balance.rounded()
            $0.availableBalance = balance.rounded()
            $0.balanceAsOf = Date()
        }
        recordSnapshot(accountID: id, day: Days.today, current: balance.rounded())
    }

    public func account(_ id: UUID) -> Account? { ledger.accounts.first { $0.id == id } }

    private func recordSnapshot(accountID: UUID, day: Day, current: Decimal) {
        if let i = ledger.snapshots.firstIndex(where: { $0.accountID == accountID && $0.day == day }) {
            ledger.snapshots[i].current = current
        } else {
            ledger.snapshots.append(BalanceSnapshot(accountID: accountID, day: day, current: current))
        }
    }

    // MARK: Transactions

    public func upsertTransaction(accountID: UUID, _ t: ImportedTransaction) {
        if let i = ledger.transactions.firstIndex(where: { $0.accountID == accountID && $0.externalID == t.externalID }) {
            var existing = ledger.transactions[i]
            apply(t, to: &existing, keepNote: true)
            ledger.transactions[i] = existing
        } else {
            var new = LedgerTransaction(accountID: accountID, externalID: t.externalID, day: t.day, description: t.description, amount: t.amount)
            apply(t, to: &new, keepNote: false)
            ledger.transactions.append(new)
        }
    }

    private func apply(_ t: ImportedTransaction, to tx: inout LedgerTransaction, keepNote: Bool) {
        tx.day = t.day
        tx.description = t.description
        tx.merchantName = t.merchantName
        tx.counterparty = t.counterparty
        tx.amount = t.amount.rounded()
        tx.currency = t.currency
        tx.category = t.category
        tx.categoryDetail = t.categoryDetail
        tx.paymentChannel = t.paymentChannel
        tx.pending = t.pending
        tx.fundedExternally = t.fundedExternally
        if !keepNote || tx.note == nil { tx.note = t.note }
    }

    public func removeTransactions(externalIDs: Set<String>, connectionID: UUID) {
        let accountIDs = Set(ledger.accounts.filter { $0.connectionID == connectionID }.map(\.id))
        ledger.transactions.removeAll { accountIDs.contains($0.accountID) && externalIDs.contains($0.externalID) }
    }

    public func updateTransaction(_ id: UUID, _ change: (inout LedgerTransaction) -> Void) {
        guard let i = ledger.transactions.firstIndex(where: { $0.id == id }) else { return }
        change(&ledger.transactions[i])
    }

    public func transaction(_ id: UUID) -> LedgerTransaction? { ledger.transactions.first { $0.id == id } }

    // MARK: Statement import

    public struct ImportResult: Sendable {
        public var institution: String
        public var accountID: UUID
        public var imported: Int
        public var balance: Decimal?
        public var matched: Int
        public var warnings: [String]
    }

    /// Idempotent: re-importing the same or overlapping statements doesn't duplicate anything.
    @discardableResult
    public func importStatement(_ s: ParsedStatement) -> ImportResult {
        var existingAccount = ledger.accounts.first { a in
            a.externalID == s.accountExternalID && connection(a.connectionID)?.source == s.source
        }
        // A wallet first created from notification emails doesn't know its handle yet; adopt it.
        if existingAccount == nil, let i = ledger.accounts.firstIndex(where: { a in
            a.kind == .wallet && a.subtype == s.subtype && connection(a.connectionID)?.source == s.source
                && (a.externalID == "venmo" || a.externalID == "paypal-USD")
        }) {
            ledger.accounts[i].externalID = s.accountExternalID
            ledger.accounts[i].name = s.accountName
            existingAccount = ledger.accounts[i]
        }
        let connectionID = existingAccount?.connectionID ?? addConnection(Connection(source: s.source, institutionName: s.institution)).id
        let asOf = s.balanceAsOf.flatMap { Days.date($0) }.map { Calendar.current.date(bySettingHour: 23, minute: 59, second: 59, of: $0) ?? $0 }
        let accountID: UUID
        if let balance = s.balance, let asOf {
            accountID = upsertAccount(connectionID: connectionID, AccountUpdate(
                externalID: s.accountExternalID, name: s.accountName, kind: .wallet, subtype: s.subtype,
                currentBalance: balance, availableBalance: balance, currency: s.currency, balanceAsOf: asOf))
        } else if let existingAccount {
            accountID = existingAccount.id
        } else {
            accountID = upsertAccount(connectionID: connectionID, AccountUpdate(
                externalID: s.accountExternalID, name: s.accountName, kind: .wallet, subtype: s.subtype,
                currentBalance: nil, currency: s.currency, balanceAsOf: .distantPast))
        }
        for t in s.transactions { upsertTransaction(accountID: accountID, t) }
        dropEmailRowsCoveredByStatement(accountID: accountID)
        updateConnection(connectionID) { $0.lastSyncedAt = Date() }
        let matched = reconcileWalletFunding()
        return ImportResult(institution: s.institution, accountID: accountID, imported: s.transactions.count,
                            balance: s.balance, matched: matched, warnings: s.warnings)
    }

    // MARK: Reconciliation

    /// Pairs Venmo/PayPal payments funded by a linked bank/card with that bank/card charge
    /// ("VENMO *PAT", "PAYPAL *STORE"). The wallet row stays in spending (it knows who and what);
    /// the bank/card row is excluded so the money isn't counted twice.
    @discardableResult
    public func reconcileWalletFunding() -> Int {
        releaseBrokenPairs()
        let kinds = Dictionary(uniqueKeysWithValues: ledger.accounts.map { ($0.id, $0.kind) })
        var matched = 0
        // Oldest first, so a later payment can't take the charge that belongs to an earlier one.
        let oldestFirst = ledger.transactions.indices.sorted { a, b in
            ledger.transactions[a].day != ledger.transactions[b].day ? ledger.transactions[a].day < ledger.transactions[b].day : a < b
        }
        for w in oldestFirst {
            let wallet = ledger.transactions[w]
            guard wallet.fundedExternally, wallet.matchedTransactionID == nil, wallet.amount < 0 else { continue }
            let service = wallet.paymentChannel == "venmo" ? "venmo" : "paypal"
            let lo = Days.adding(-1, to: wallet.day), hi = Days.adding(5, to: wallet.day)
            let distance = { (d: Day) in abs((Days.date(d)?.timeIntervalSince1970 ?? 0) - (Days.date(wallet.day)?.timeIntervalSince1970 ?? 0)) }
            let candidate = ledger.transactions.indices
                .filter { i in
                    let t = ledger.transactions[i]
                    guard let kind = kinds[t.accountID], kind == .depository || kind == .credit else { return false }
                    return t.matchedTransactionID == nil && t.amount == wallet.amount && t.day >= lo && t.day <= hi
                        && Self.statementMentions(service, t)
                }
                .min { distance(ledger.transactions[$0].day) < distance(ledger.transactions[$1].day) }
            guard let b = candidate else { continue }
            ledger.transactions[b].matchedTransactionID = wallet.id
            ledger.transactions[b].excludeFromSpending = true
            ledger.transactions[w].matchedTransactionID = ledger.transactions[b].id
            matched += 1
        }
        return matched
    }

    /// Whether a bank/card line is a Venmo or PayPal charge ("VENMO *PAT", "PAYPAL *STORE", "PP*STORE").
    static func statementMentions(_ service: String, _ t: LedgerTransaction) -> Bool {
        let text = (t.description + " " + (t.merchantName ?? "")).uppercased()
        if service == "venmo" { return text.contains("VENMO") }
        return text.contains("PAYPAL") || text.hasPrefix("PP*") || text.contains(" PP*")
    }

    /// A pairing only holds while both halves exist and point at each other. Rows disappear:
    /// a pending card charge is replaced by its posted version, and an email-derived Venmo/PayPal
    /// row is replaced by the statement row. Left alone, the survivor would stay "paired" with
    /// nothing, never re-pair, and its twin would be counted a second time.
    func releaseBrokenPairs() {
        let byID = Dictionary(uniqueKeysWithValues: ledger.transactions.map { ($0.id, $0) })
        let kinds = Dictionary(uniqueKeysWithValues: ledger.accounts.map { ($0.id, $0.kind) })
        for i in ledger.transactions.indices {
            guard let other = ledger.transactions[i].matchedTransactionID else { continue }
            if let twin = byID[other], twin.matchedTransactionID == ledger.transactions[i].id { continue }
            ledger.transactions[i].matchedTransactionID = nil
            // Only the bank/card half was excluded by the pairing; the wallet half never is.
            if let kind = kinds[ledger.transactions[i].accountID], kind == .depository || kind == .credit {
                ledger.transactions[i].excludeFromSpending = false
            }
        }
    }

    // MARK: Queries

    public func countsAsSpending(_ t: LedgerTransaction) -> Bool {
        t.amount < 0 && !t.excludeFromSpending && !transferCategories.contains(t.category ?? "")
            && account(t.accountID)?.hidden == false
    }

    public struct CategoryTotal: Identifiable, Hashable, Sendable {
        public var category: String
        public var total: Decimal
        public var count: Int
        public var id: String { category }
    }

    public func spendingByCategory(since: Day, until: Day? = nil) -> [CategoryTotal] {
        var totals: [String: (Decimal, Int)] = [:]
        for t in ledger.transactions where t.day >= since && (until == nil || t.day <= until!) && countsAsSpending(t) {
            let key = t.category ?? "UNCATEGORIZED"
            let cur = totals[key] ?? (0, 0)
            totals[key] = (cur.0 - t.amount, cur.1 + 1)
        }
        return totals.map { CategoryTotal(category: $0.key, total: $0.value.0, count: $0.value.1) }.sorted { $0.total > $1.total }
    }

    public struct MerchantTotal: Identifiable, Hashable, Sendable {
        public var name: String
        public var total: Decimal
        public var count: Int
        public var id: String { name }
    }

    public func merchants(in category: String, since: Day, until: Day? = nil) -> [MerchantTotal] {
        var totals: [String: (Decimal, Int)] = [:]
        for t in ledger.transactions where t.day >= since && (until == nil || t.day <= until!) && countsAsSpending(t) && (t.category ?? "UNCATEGORIZED") == category {
            let key = t.merchantName ?? t.counterparty ?? t.description
            let cur = totals[key] ?? (0, 0)
            totals[key] = (cur.0 - t.amount, cur.1 + 1)
        }
        return totals.map { MerchantTotal(name: $0.key, total: $0.value.0, count: $0.value.1) }.sorted { $0.total > $1.total }
    }

    public func income(since: Day, until: Day? = nil) -> Decimal {
        ledger.transactions.filter { t in
            t.day >= since && (until == nil || t.day <= until!) && t.amount > 0 && !["TRANSFER_IN", "LOAN_PAYMENTS"].contains(t.category ?? "")
                && [AccountKind.depository, .wallet].contains(account(t.accountID)?.kind) && account(t.accountID)?.hidden == false
        }.reduce(0) { $0 + $1.amount }
    }

    public struct NetWorth: Sendable {
        public var assets: Decimal
        public var liabilities: Decimal
        public var total: Decimal { assets - liabilities }
    }

    public var netWorth: NetWorth {
        var n = NetWorth(assets: 0, liabilities: 0)
        for a in ledger.accounts where !a.hidden {
            let bal = a.currentBalance ?? 0
            if a.kind.isLiability { n.liabilities += bal } else { n.assets += bal }
        }
        return n
    }

    public struct HistoryPoint: Identifiable, Hashable, Sendable {
        public var day: Day
        public var date: Date
        public var value: Decimal
        public var id: Day { day }
    }

    /// Daily net worth from balance snapshots, carrying each account's last known balance forward.
    public func netWorthHistory(days: Int = 180) -> [HistoryPoint] {
        let kinds = Dictionary(uniqueKeysWithValues: ledger.accounts.map { ($0.id, ($0.kind, $0.hidden)) })
        let snaps = ledger.snapshots.sorted { $0.day < $1.day }
        let today = Days.today
        let start = Days.adding(-days, to: today)
        var latest: [UUID: Decimal] = [:]
        func apply(_ s: BalanceSnapshot) {
            guard let (kind, hidden) = kinds[s.accountID], !hidden else { return }
            latest[s.accountID] = kind.isLiability ? -s.current : s.current
        }
        var points: [HistoryPoint] = []
        var i = 0
        // Fold in history from before the window so the first point is correct.
        while i < snaps.count, snaps[i].day < start {
            apply(snaps[i])
            i += 1
        }
        var day = start
        while day <= today {
            while i < snaps.count, snaps[i].day <= day {
                apply(snaps[i])
                i += 1
            }
            if !latest.isEmpty, let date = Days.date(day) {
                points.append(HistoryPoint(day: day, date: date, value: latest.values.reduce(0, +)))
            }
            day = Days.adding(1, to: day)
        }
        return points
    }

    public func balanceHistory(accountID: UUID) -> [HistoryPoint] {
        ledger.snapshots.filter { $0.accountID == accountID }.sorted { $0.day < $1.day }
            .compactMap { s in Days.date(s.day).map { HistoryPoint(day: s.day, date: $0, value: s.current) } }
    }

    public struct TransactionQuery: Sendable {
        public var accountID: UUID?
        public var text = ""
        public var category: String?
        public var since: Day?
        public var limit = 500
        public init(accountID: UUID? = nil, text: String = "", category: String? = nil, since: Day? = nil, limit: Int = 500) {
            self.accountID = accountID; self.text = text; self.category = category; self.since = since; self.limit = limit
        }
    }

    public func transactions(_ q: TransactionQuery) -> [LedgerTransaction] {
        let needle = q.text.trimmingCharacters(in: .whitespaces)
        let hidden = Set(ledger.accounts.filter(\.hidden).map(\.id))
        var result = ledger.transactions.filter { t in
            if let a = q.accountID { guard t.accountID == a else { return false } } else if hidden.contains(t.accountID) { return false }
            if let c = q.category, (t.category ?? "UNCATEGORIZED") != c { return false }
            if let s = q.since, t.day < s { return false }
            if !needle.isEmpty {
                let hay = [t.description, t.merchantName, t.counterparty, t.note].compactMap { $0 }
                if !hay.contains(where: { $0.localizedCaseInsensitiveContains(needle) }) { return false }
            }
            return true
        }
        result.sort { $0.day != $1.day ? $0.day > $1.day : $0.description < $1.description }
        return Array(result.prefix(q.limit))
    }
}
