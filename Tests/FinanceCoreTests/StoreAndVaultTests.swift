import CryptoKit
import Foundation
import Testing
@testable import FinanceCore

@Suite struct StoreTests {
    @Test func importIsIdempotentAndReconcilesCardFundedPayments() throws {
        let store = FinanceStore()
        let chase = store.addConnection(Connection(source: .manual, institutionName: "Chase"))
        let card = store.upsertAccount(connectionID: chase.id, .init(externalID: "card", name: "Chase Visa", kind: .credit, currentBalance: 85))
        store.upsertTransaction(accountID: card, ImportedTransaction(externalID: "c1", day: "2026-10-10", description: "VENMO *PAT PAL", amount: -85))
        store.upsertTransaction(accountID: card, ImportedTransaction(externalID: "c2", day: "2026-10-10", description: "GROCERY STORE", amount: -85))

        let venmo = try VenmoImporter.parse(fixture("venmo"))
        let r1 = store.importStatement(venmo)
        let r2 = store.importStatement(venmo)
        #expect(r1.accountID == r2.accountID)
        #expect(store.ledger.transactions.filter { $0.accountID == r1.accountID }.count == 4)
        #expect(store.account(r1.accountID)?.currentBalance == Decimal(string: "125.50"))
        #expect(store.account(r1.accountID)?.kind == .wallet)
        #expect(r1.matched == 1 && r2.matched == 0)

        let venmoCharge = try #require(store.ledger.transactions.first { $0.externalID == "c1" })
        let grocery = try #require(store.ledger.transactions.first { $0.externalID == "c2" })
        #expect(venmoCharge.excludeFromSpending && venmoCharge.matchedTransactionID != nil)
        #expect(!grocery.excludeFromSpending && grocery.matchedTransactionID == nil)

        // Spending counts the Venmo concert payment once (from Venmo), plus dinner and groceries.
        let spent = store.spendingByCategory(since: "2026-10-01").reduce(Decimal(0)) { $0 + $1.total }
        #expect(spent == Decimal(string: "194.50")) // 24.50 + 85 (Venmo) + 85 (grocery)
    }

    @Test func pendingCardChargeReplacedByPostedIsStillCountedOnce() throws {
        let store = FinanceStore()
        let chase = store.addConnection(Connection(source: .manual, institutionName: "Chase"))
        let card = store.upsertAccount(connectionID: chase.id, .init(externalID: "card", name: "Chase Visa", kind: .credit, currentBalance: 85))
        var pending = ImportedTransaction(externalID: "pending-1", day: "2026-10-10", description: "VENMO *PAT PAL", amount: -85)
        pending.pending = true
        store.upsertTransaction(accountID: card, pending)
        store.importStatement(try VenmoImporter.parse(fixture("venmo")))
        #expect(store.ledger.transactions.first { $0.externalID == "pending-1" }?.excludeFromSpending == true)

        // The bank swaps the pending charge for a posted one with a new ID.
        store.removeTransactions(externalIDs: ["pending-1"], connectionID: chase.id)
        store.upsertTransaction(accountID: card, ImportedTransaction(externalID: "posted-1", day: "2026-10-11", description: "VENMO *PAT PAL", amount: -85))
        #expect(store.reconcileWalletFunding() == 1)

        let posted = try #require(store.ledger.transactions.first { $0.externalID == "posted-1" })
        #expect(posted.excludeFromSpending && posted.matchedTransactionID != nil)
        let spent = store.spendingByCategory(since: "2026-10-01").reduce(Decimal(0)) { $0 + $1.total }
        #expect(spent == Decimal(string: "109.50")) // 24.50 + 85, each once
        #expect(store.reconcileWalletFunding() == 0, "idempotent")
    }

    @Test func emailRowReplacedByStatementKeepsCardChargeExcluded() throws {
        let store = FinanceStore()
        let chase = store.addConnection(Connection(source: .manual, institutionName: "Chase"))
        let card = store.upsertAccount(connectionID: chase.id, .init(externalID: "card", name: "Chase Visa", kind: .credit, currentBalance: 85))
        store.upsertTransaction(accountID: card, ImportedTransaction(externalID: "c1", day: "2026-10-09", description: "VENMO *PAT PAL", amount: -85))
        let email = ParsedWalletPayment(service: .venmo, externalID: "email:abc", day: "2026-10-09", amount: -85,
                                        counterparty: "Pat Pal", note: "Concert tickets", fundedExternally: true)
        #expect(store.addWalletPayment(email))
        #expect(store.reconcileWalletFunding() == 1)

        // The statement arrives and replaces the email row.
        let r = store.importStatement(try VenmoImporter.parse(fixture("venmo")))
        #expect(!store.ledger.transactions.contains { $0.externalID.hasPrefix("email:") })
        let charge = try #require(store.ledger.transactions.first { $0.externalID == "c1" })
        let concert = try #require(store.ledger.transactions.first { $0.externalID == "4003" })
        #expect(charge.excludeFromSpending && charge.matchedTransactionID == concert.id && concert.matchedTransactionID == charge.id)
        #expect(r.matched == 1, "re-paired to the statement row")
        let spent = store.spendingByCategory(since: "2026-10-01").reduce(Decimal(0)) { $0 + $1.total }
        #expect(spent == Decimal(string: "109.50"))
    }

    @Test func eachSamePaymentTakesItsOwnCardCharge() throws {
        let store = FinanceStore()
        let chase = store.addConnection(Connection(source: .manual, institutionName: "Chase"))
        let card = store.upsertAccount(connectionID: chase.id, .init(externalID: "card", name: "Chase Visa", kind: .credit, currentBalance: 20))
        // Two $10 Venmo payments on consecutive days; the card posted both a day late. The later
        // charge is stored first, so a naive pass would hand it to the earlier payment.
        store.upsertTransaction(accountID: card, ImportedTransaction(externalID: "late", day: "2026-10-13", description: "VENMO *SAM", amount: -10))
        store.upsertTransaction(accountID: card, ImportedTransaction(externalID: "early", day: "2026-10-12", description: "VENMO *SAM", amount: -10))
        for (id, day) in [("email:2", "2026-10-12"), ("email:1", "2026-10-11")] {
            store.addWalletPayment(ParsedWalletPayment(service: .venmo, externalID: id, day: day, amount: -10,
                                                       counterparty: day == "2026-10-11" ? "Sam A" : "Sam B", note: nil, fundedExternally: true))
        }
        #expect(store.reconcileWalletFunding() == 2)
        func pair(_ external: String) -> String? {
            guard let t = store.ledger.transactions.first(where: { $0.externalID == external }),
                  let other = t.matchedTransactionID else { return nil }
            return store.ledger.transactions.first(where: { $0.id == other })?.externalID
        }
        #expect(pair("email:1") == "early")
        #expect(pair("email:2") == "late")
    }

    @Test func paypalCardLinesWithPPPrefixPair() throws {
        let store = FinanceStore()
        let chase = store.addConnection(Connection(source: .manual, institutionName: "Chase"))
        let card = store.upsertAccount(connectionID: chase.id, .init(externalID: "card", name: "Chase Visa", kind: .credit, currentBalance: 38))
        store.upsertTransaction(accountID: card, ImportedTransaction(externalID: "c1", day: "2026-10-15", description: "PP*CERAMICSTUDIO", amount: -38))
        store.upsertTransaction(accountID: card, ImportedTransaction(externalID: "c2", day: "2026-10-15", description: "SNAPP*SOMETHING", amount: -38))
        store.addWalletPayment(ParsedWalletPayment(service: .paypal, externalID: "7AB12345CD678901E", day: "2026-10-14", amount: -38,
                                                   counterparty: "Ceramic Studio", note: nil, fundedExternally: true))
        #expect(store.reconcileWalletFunding() == 1)
        #expect(store.ledger.transactions.first { $0.externalID == "c1" }?.excludeFromSpending == true)
        #expect(store.ledger.transactions.first { $0.externalID == "c2" }?.excludeFromSpending == false)
    }

    @Test func olderStatementNeverOverwritesNewerBalance() throws {
        let store = FinanceStore()
        var s = try VenmoImporter.parse(fixture("venmo"))
        store.importStatement(s)
        s.balance = 1
        s.balanceAsOf = "2026-01-01"
        let r = store.importStatement(s)
        #expect(store.account(r.accountID)?.currentBalance == Decimal(string: "125.50"))
    }

    @Test func netWorthAndRemoval() throws {
        let store = FinanceStore()
        let bank = store.addConnection(Connection(source: .manual, institutionName: "Bank"))
        store.upsertAccount(connectionID: bank.id, .init(externalID: "chk", name: "Checking", kind: .depository, currentBalance: 1000))
        store.upsertAccount(connectionID: bank.id, .init(externalID: "cc", name: "Card", kind: .credit, currentBalance: 250))
        #expect(store.netWorth.total == 750)
        #expect(store.netWorthHistory(days: 3).last?.value == 750)
        store.removeConnection(bank.id)
        #expect(store.ledger.accounts.isEmpty && store.ledger.snapshots.isEmpty)
    }
}

@Suite struct VaultTests {
    func tempVault() -> Vault {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ft-\(UUID().uuidString)")
        return Vault(directory: dir, keyProvider: SoftwareKeyProvider())
    }

    @Test func roundTripLockUnlock() throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let code = try vault.create()
        #expect(code.range(of: #"^([A-HJ-KM-NP-Z2-9]{5}-){5}[A-HJ-KM-NP-Z2-9]{5}$"#, options: .regularExpression) != nil)

        var ledger = Ledger()
        ledger.settings.plaidSecret = "super-secret-value-123"
        try vault.save(ledger)
        vault.lock()
        #expect(!vault.isUnlocked)
        #expect(throws: VaultError.locked) { try vault.save(ledger) }

        // Nothing readable on disk.
        let sealed = try Data(contentsOf: vault.ledgerURL)
        #expect(sealed.range(of: Data("super-secret".utf8)) == nil)
        let attrs = try FileManager.default.attributesOfItem(atPath: vault.ledgerURL.path)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)

        #expect(try vault.unlock(context: nil).settings.plaidSecret == "super-secret-value-123")
        vault.lock()
        #expect(throws: VaultError.wrongRecoveryCode) { try vault.unlock(recoveryCode: "AAAAA-AAAAA-AAAAA-AAAAA-AAAAA-AAAAA") }
        #expect(try vault.unlock(recoveryCode: code.lowercased().replacingOccurrences(of: "-", with: " ")).settings.plaidSecret == "super-secret-value-123")
    }

    @Test func rotateRecoveryAndReenrollDevice() throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        let old = try vault.create()
        let new = try vault.rotateRecoveryCode()
        try vault.enrollDevice(label: "Second")
        let first = try #require(try vault.header().deviceKeys.first)
        try vault.removeDevice(first.id)
        vault.lock()
        #expect(throws: VaultError.wrongRecoveryCode) { try vault.unlock(recoveryCode: old) }
        _ = try vault.unlock(recoveryCode: new)
        vault.lock()
        _ = try vault.unlock(context: nil) // the "Second" device key
    }

    @Test func tamperedLedgerIsRejected() throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        _ = try vault.create()
        vault.lock()
        var data = try Data(contentsOf: vault.ledgerURL)
        data[data.count - 1] ^= 0xFF
        try data.write(to: vault.ledgerURL)
        #expect(throws: VaultError.self) { try vault.unlock(context: nil) }
    }

    @Test func staleSaveNeverOverwritesNewerOne() throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        _ = try vault.create()
        var older = Ledger(), newer = Ledger()
        older.settings.plaidClientID = "older"
        newer.settings.plaidClientID = "newer"
        // The app locks (saving revision 2) while a background save of revision 1 is still on its way.
        try vault.save(newer, revision: 2)
        try vault.save(older, revision: 1)
        vault.lock()
        try vault.save(older, revision: 1) // also harmless once locked: nothing newer to write
        #expect(try vault.unlock(context: nil).settings.plaidClientID == "newer")
        try vault.save(older, revision: 3)
        vault.lock()
        #expect(try vault.unlock(context: nil).settings.plaidClientID == "older")
    }

    @Test func createNeverReplacesExistingData() throws {
        let vault = tempVault()
        defer { try? FileManager.default.removeItem(at: vault.directory) }
        _ = try vault.create()
        let before = try Data(contentsOf: vault.ledgerURL)
        #expect(throws: VaultError.alreadyExists) { try vault.create() }
        try FileManager.default.removeItem(at: vault.headerURL) // keys.json lost, ledger still there
        #expect(throws: VaultError.alreadyExists) { try vault.create() }
        #expect(try Data(contentsOf: vault.ledgerURL) == before)
    }
}

@Suite struct PlaidEnvironmentTests {
    @Test func tokensNameTheirEnvironment() {
        #expect(PlaidEnvironment(accessToken: "access-sandbox-1b2c-3d4e") == .sandbox)
        #expect(PlaidEnvironment(accessToken: "access-production-1b2c-3d4e") == .production)
        #expect(PlaidEnvironment(accessToken: "access-development-1b2c") == nil)
        #expect(PlaidEnvironment(accessToken: "something else") == nil)
    }

    @Test func mismatchIsReportedBeforeCallingPlaid() async {
        let production = PlaidClient(clientID: "id", secret: "secret", environment: .production)
        #expect(production.environmentMismatch(accessToken: "access-production-1b2c-3d4e") == nil)
        #expect(production.environmentMismatch(accessToken: "access-sandbox-1b2c-3d4e")?.errorCode == "ENVIRONMENT_MISMATCH")
        await #expect(throws: PlaidError.self) {
            try await production.fetch(connectionID: UUID(), accessToken: "access-sandbox-1b2c-3d4e", cursor: nil, realtimeBalances: false)
        }
    }
}
