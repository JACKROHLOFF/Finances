import Foundation
import Testing
@testable import FinanceCore

private func email(from: String, subject: String, _ text: String, day: Day = "2026-10-14") -> EmailMessage {
    EmailMessage(id: "m-\(subject.hashValue)", from: from, subject: subject, date: Days.date(day)!.addingTimeInterval(12 * 3600), text: text)
}

@Suite struct AmazonExportTests {
    @Test func groupsItemsAndShipments() throws {
        let orders = try AmazonOrderImporter.parse(fixture("amazon-orders"))
        #expect(orders.count == 1, "cancelled orders are skipped")
        let o = try #require(orders.first)
        #expect(o.orderNumber == "112-1234567-7654321")
        #expect(o.day == "2026-10-14")
        #expect(o.items.map(\.title) == ["Anker USB-C Hub, 7-in-1", "Paper Towels, 6 Rolls"])
        #expect(o.items[1].quantity == 2)
        #expect(o.total == Decimal(string: "54.74"))
        #expect(o.charges == [Decimal(string: "27.36")!, Decimal(string: "27.38")!], "one charge per ship date")
        #expect(o.paymentHint == "Visa - 1234")
    }

    @Test func matchesEachShipmentToItsCardCharge() throws {
        let store = FinanceStore()
        let chase = store.addConnection(Connection(source: .manual, institutionName: "Chase"))
        let card = store.upsertAccount(connectionID: chase.id, .init(externalID: "cc", name: "Sapphire", kind: .credit, currentBalance: 0))
        store.upsertTransaction(accountID: card, ImportedTransaction(externalID: "a", day: "2026-10-15", description: "AMZN Mktp US*2K4AB1", amount: Decimal(string: "-27.36")!))
        store.upsertTransaction(accountID: card, ImportedTransaction(externalID: "b", day: "2026-10-17", description: "Amazon.com*9Z1CD2", amount: Decimal(string: "-27.38")!))
        store.upsertTransaction(accountID: card, ImportedTransaction(externalID: "c", day: "2026-10-17", description: "SHELL OIL", amount: Decimal(string: "-27.38")!))

        let result = try store.importFile(text: fixture("amazon-orders"))
        #expect(result.summary.contains("2 matched"))
        let a = try #require(store.ledger.transactions.first { $0.externalID == "a" })
        let c = try #require(store.ledger.transactions.first { $0.externalID == "c" })
        #expect(a.orderID != nil && a.note == "Anker USB-C Hub, 7-in-1 + 1 more")
        #expect(c.orderID == nil, "same amount but not Amazon")
        #expect(store.matchOrders() == 0, "idempotent")
    }
}

@Suite struct OrderMatchingTests {
    private func setup() -> (FinanceStore, UUID) {
        let store = FinanceStore()
        let chase = store.addConnection(Connection(source: .manual, institutionName: "Chase"))
        let card = store.upsertAccount(connectionID: chase.id, .init(externalID: "cc", name: "Sapphire", kind: .credit, currentBalance: 0))
        return (store, card)
    }

    @Test func sameAmountOrdersEachTakeTheirOwnCharge() {
        let (store, card) = setup()
        // The later charge is stored first; each order must still end up with the charge nearest its own date.
        store.upsertTransaction(accountID: card, ImportedTransaction(externalID: "late", day: "2026-10-17", description: "AMZN Mktp US*B", amount: -20))
        store.upsertTransaction(accountID: card, ImportedTransaction(externalID: "early", day: "2026-10-15", description: "AMZN Mktp US*A", amount: -20))
        store.upsertOrder(ParsedOrder(retailer: .amazon, orderNumber: "111-0000001-0000001", day: "2026-10-14", total: 20, items: [OrderItem(title: "First")]))
        store.upsertOrder(ParsedOrder(retailer: .amazon, orderNumber: "111-0000002-0000002", day: "2026-10-16", total: 20, items: [OrderItem(title: "Second")]))
        #expect(store.matchOrders() == 2)
        #expect(store.ledger.transactions.first { $0.externalID == "early" }?.note == "First")
        #expect(store.ledger.transactions.first { $0.externalID == "late" }?.note == "Second")
        #expect(store.matchOrders() == 0, "idempotent")
    }

    @Test func orderRelinksWhenPendingChargeIsReplacedByPosted() {
        let (store, card) = setup()
        var pending = ImportedTransaction(externalID: "pending", day: "2026-10-15", description: "AMAZON.COM*1A2B3", amount: -20)
        pending.pending = true
        store.upsertTransaction(accountID: card, pending)
        let id = store.upsertOrder(ParsedOrder(retailer: .amazon, orderNumber: "111-0000001-0000001", day: "2026-10-14", total: 20, items: [OrderItem(title: "Cable")]))
        #expect(store.matchOrders() == 1)

        let chase = store.ledger.accounts.first { $0.id == card }!.connectionID
        store.removeTransactions(externalIDs: ["pending"], connectionID: chase)
        store.upsertTransaction(accountID: card, ImportedTransaction(externalID: "posted", day: "2026-10-16", description: "AMAZON.COM*1A2B3", amount: -20))
        #expect(store.matchOrders() == 1)
        let posted = store.ledger.transactions.first { $0.externalID == "posted" }
        #expect(posted?.orderID == id)
        #expect(store.order(id)?.matchedTransactionIDs == [posted!.id], "no stale link left behind")
    }
}

@Suite struct ReceiptParserTests {
    @Test func amazonConfirmationAndShipment() throws {
        let confirm = email(from: "\"Amazon.com\" <auto-confirm@amazon.com>",
                            subject: "Ordered: \"Anker USB-C Hub, 7-in-1...\" and 1 more item",
                            "Thanks for your order, Jack!\nOrder #\n112-1234567-7654321\nOrder Total:\n$54.74\nPaid with Visa ending in 1234")
        guard case .order(let o) = try #require(ReceiptParser.parse(confirm)) else { Issue.record("not an order"); return }
        #expect(o.retailer == .amazon && o.orderNumber == "112-1234567-7654321")
        #expect(o.total == Decimal(string: "54.74"))
        #expect(o.items.first?.title == "Anker USB-C Hub, 7-in-1")
        #expect(o.items.count == 2)

        let shipped = email(from: "shipment-tracking@amazon.com", subject: "Shipped: \"Anker USB-C Hub...\"",
                            "Your package is on the way.\nOrder # 112-1234567-7654321\nShipment Total: $27.36", day: "2026-10-15")
        guard case .order(let s) = try #require(ReceiptParser.parse(shipped)) else { Issue.record("not an order"); return }
        #expect(s.charges == [Decimal(string: "27.36")!] && s.total == nil)
    }

    @Test func targetAndWalmart() throws {
        let t = email(from: "Target <orders@oe.target.com>", subject: "Thanks for your order!",
                      "Order #102003004005\n2 x Paper towels $12.99\nMilk $4.49\nSubtotal $30.47\nTax $2.51\nTotal $32.98\nTarget Circle Card ending in 5678")
        guard case .order(let to) = try #require(ReceiptParser.parse(t)) else { Issue.record("not an order"); return }
        #expect(to.retailer == .target && to.orderNumber == "102003004005" && to.total == Decimal(string: "32.98"))
        #expect(to.items.map(\.title) == ["Paper towels", "Milk"])
        #expect(to.items.first?.quantity == 2)

        let w = email(from: "Walmart.com <help@walmart.com>", subject: "Your Walmart order 2000-1234-5678-90 is confirmed",
                      "Order# 2000-1234-5678-90\nOrder total $64.10")
        guard case .order(let wo) = try #require(ReceiptParser.parse(w)) else { Issue.record("not an order"); return }
        #expect(wo.retailer == .walmart && wo.orderNumber == "20001234567890" && wo.total == Decimal(string: "64.10"))
    }

    @Test func marketingIsIgnored() {
        #expect(ReceiptParser.parse(email(from: "deals@target.com", subject: "Fall savings are here 🍂", "Up to 40% off. Shop now.")) == nil)
        #expect(ReceiptParser.parse(email(from: "store-news@amazon.com", subject: "Recommended for you", "Deals on things you viewed")) == nil)
        #expect(ReceiptParser.parse(email(from: "someone@example.com", subject: "You paid Sam $5.00", "")) == nil)
    }

    @Test func venmoPayments() throws {
        let paid = email(from: "Venmo <venmo@venmo.com>", subject: "You paid Sam Rivera $24.07",
                         "You paid Sam Rivera\n$24.07\nDinner 🍜\nPayment method: Visa ending in 1234\nTransaction ID 4012345678901234567")
        guard case .wallet(let p) = try #require(ReceiptParser.parse(paid)) else { Issue.record("not a payment"); return }
        #expect(p.service == .venmo && p.amount == Decimal(string: "-24.07") && p.counterparty == "Sam Rivera")
        #expect(p.externalID == "4012345678901234567" && p.fundedExternally && p.note == "Dinner 🍜")

        let got = email(from: "venmo@venmo.com", subject: "Alex Kim paid you $64.20", "Utilities split\nVenmo balance")
        guard case .wallet(let g) = try #require(ReceiptParser.parse(got)) else { Issue.record("not a payment"); return }
        #expect(g.amount == Decimal(string: "64.20") && g.counterparty == "Alex Kim" && !g.fundedExternally && g.externalID.hasPrefix("email:"))
    }

    @Test func paypalReceipt() throws {
        let m = email(from: "service@paypal.com", subject: "Receipt for your payment to Ceramic Studio",
                      "You sent $38.00 USD to Ceramic Studio\nTransaction ID: 7AB12345CD678901E\nPaid with: Visa x-1234")
        guard case .wallet(let p) = try #require(ReceiptParser.parse(m)) else { Issue.record("not a payment"); return }
        #expect(p.service == .paypal && p.amount == -38 && p.counterparty == "Ceramic Studio")
        #expect(p.externalID == "7AB12345CD678901E" && p.fundedExternally)
    }

    @Test func emailPaymentsDeduplicateAgainstStatements() throws {
        let store = FinanceStore()
        let payment = ParsedWalletPayment(service: .venmo, externalID: "email:abc", day: "2026-10-02", amount: Decimal(string: "-24.50")!,
                                          counterparty: "Sam Friend", note: "Dinner", fundedExternally: false)
        #expect(store.addWalletPayment(payment))
        #expect(!store.addWalletPayment(payment), "same email twice")
        // The statement for the same month arrives: the email row is replaced by the statement row.
        let r = store.importStatement(try VenmoImporter.parse(fixture("venmo")))
        let rows = store.ledger.transactions.filter { $0.accountID == r.accountID }
        #expect(rows.count == 4)
        #expect(!rows.contains { $0.externalID.hasPrefix("email:") })
        #expect(store.ledger.accounts.filter { $0.subtype == "venmo" }.count == 1, "email-created account adopted by the statement")
    }

    @Test func htmlIsFlattened() {
        let text = HTMLText.strip("<html><style>.x{}</style><table><tr><td>Order total</td><td>&#36;12.00</td></tr></table></html>")
        #expect(ReceiptParser.money(after: ["Order total"], in: text) == 12)
    }
}

@Suite struct LedgerCompatibilityTests {
    @Test func versionOneLedgerStillDecodes() throws {
        let v1 = #"{"version":1,"settings":{"plaidEnvironment":"sandbox","realtimeBalances":false},"connections":[],"accounts":[],"snapshots":[],"transactions":[]}"#
        let ledger = try JSONDecoder().decode(Ledger.self, from: Data(v1.utf8))
        #expect(ledger.orders.isEmpty && ledger.settings.gmailConnected == false)
    }
}
