import Foundation

/// Fetched data for one Plaid Item, ready to apply to the store in one step.
public struct PlaidFetch: Sendable {
    public var connectionID: UUID
    public var accounts: [PlaidClient.PlaidAccount]
    public var added: [PlaidClient.PlaidTransaction]
    public var modified: [PlaidClient.PlaidTransaction]
    public var removed: [String]
    public var cursor: String?
}

public extension PlaidClient {
    /// Network only — safe to run off the main actor. Fetches every page first, then the caller
    /// applies atomically (Plaid's recommended pattern), restarting if data changed mid-pagination.
    func fetch(connectionID: UUID, accessToken: String, cursor: String?, realtimeBalances: Bool) async throws -> PlaidFetch {
        if let mismatch = environmentMismatch(accessToken: accessToken) { throw mismatch }
        let accounts = try await self.accounts(accessToken: accessToken, realtime: realtimeBalances)
        var attempt = 0
        while true {
            var result = PlaidFetch(connectionID: connectionID, accounts: accounts, added: [], modified: [], removed: [], cursor: cursor)
            do {
                var more = true
                while more {
                    let page = try await syncTransactions(accessToken: accessToken, cursor: result.cursor)
                    result.added += page.added
                    result.modified += page.modified
                    result.removed += page.removed.map(\.transactionId)
                    if !page.nextCursor.isEmpty { result.cursor = page.nextCursor }
                    more = page.hasMore
                }
                return result
            } catch let e as PlaidError where e.errorCode == "TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION" && attempt < 3 {
                attempt += 1
            }
        }
    }
}

public extension FinanceStore {
    /// Adds a newly linked Plaid Item (or refreshes the token of one linked before).
    @discardableResult
    func addPlaidItem(_ exchange: PlaidClient.Exchange, institutionName: String?, institutionID: String?) -> UUID {
        if let existing = ledger.connections.first(where: { $0.plaidItemID == exchange.itemId }) {
            updateConnection(existing.id) {
                $0.accessToken = exchange.accessToken
                $0.status = .ok
                $0.statusDetail = nil
            }
            return existing.id
        }
        var c = Connection(source: .plaid, institutionName: institutionName ?? "Bank")
        c.institutionID = institutionID
        c.plaidItemID = exchange.itemId
        c.accessToken = exchange.accessToken
        return addConnection(c).id
    }

    func apply(_ f: PlaidFetch) {
        guard let conn = connection(f.connectionID) else { return }
        var ids: [String: UUID] = [:]
        for a in f.accounts {
            let isWallet = ["paypal", "venmo", "cash app"].contains { conn.institutionName.lowercased().contains($0) } || a.subtype == "paypal"
            ids[a.accountId] = upsertAccount(connectionID: conn.id, AccountUpdate(
                externalID: a.accountId,
                name: a.name,
                officialName: a.officialName,
                mask: a.mask,
                kind: isWallet ? .wallet : (AccountKind(rawValue: a.type) ?? .other),
                subtype: a.subtype,
                currentBalance: a.balances.current,
                availableBalance: a.balances.available,
                creditLimit: a.balances.limit,
                currency: a.balances.isoCurrencyCode ?? a.balances.unofficialCurrencyCode ?? "USD"
            ))
        }
        for t in f.added + f.modified {
            guard let accountID = ids[t.accountId] else { continue }
            var imported = ImportedTransaction(
                externalID: t.transactionId,
                day: t.date,
                description: t.name,
                merchantName: t.merchantName,
                counterparty: t.counterparties?.first?.name,
                amount: -t.amount // flip to our convention: negative = money out
            )
            imported.currency = t.isoCurrencyCode ?? t.unofficialCurrencyCode ?? "USD"
            imported.category = t.personalFinanceCategory?.primary
            imported.categoryDetail = t.personalFinanceCategory?.detailed
            imported.paymentChannel = t.paymentChannel
            imported.pending = t.pending
            upsertTransaction(accountID: accountID, imported)
        }
        removeTransactions(externalIDs: Set(f.removed), connectionID: conn.id)
        updateConnection(conn.id) {
            $0.syncCursor = f.cursor
            $0.status = .ok
            $0.statusDetail = nil
            $0.lastSyncedAt = Date()
        }
    }

    func markFailed(_ connectionID: UUID, _ error: Error) {
        updateConnection(connectionID) {
            if let p = error as? PlaidError {
                $0.status = p.needsReauth ? .needsReauth : .error
                $0.statusDetail = p.displayMessage ?? p.errorMessage
            } else {
                $0.status = .error
                $0.statusDetail = error.localizedDescription
            }
        }
    }
}
