import Foundation
import Testing
@testable import FinanceCore

func fixture(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "csv", subdirectory: "Fixtures"))
    return try String(contentsOf: url, encoding: .utf8)
}

@Suite struct CSVTests {
    @Test func money() {
        #expect(CSV.money("- $24.50") == Decimal(string: "-24.50"))
        #expect(CSV.money("+ $600.00") == 600)
        #expect(CSV.money("$1,234.56") == Decimal(string: "1234.56"))
        #expect(CSV.money("-42.99") == Decimal(string: "-42.99"))
        #expect(CSV.money("(5.00)") == -5)
        #expect(CSV.money("") == nil)
        #expect(CSV.money("abc") == nil)
        #expect(CSV.money("1.2.3") == nil)
    }

    @Test func parsesQuotesCRLFAndBOM() {
        #expect(CSV.parse("\u{FEFF}a,\"b,c\",\"d \"\"q\"\"\"\r\n1,2,3\n") == [["a", "b,c", "d \"q\""], ["1", "2", "3"]])
    }

    @Test func days() {
        #expect(CSV.day("10/03/2026") == "2026-10-03")
        #expect(CSV.day("1/3/26") == "2026-01-03")
        #expect(CSV.day("2026-10-03T10:00:00") == "2026-10-03")
        #expect(CSV.day("nope") == nil)
    }
}

@Suite struct VenmoTests {
    @Test func statement() throws {
        let s = try VenmoImporter.parse(fixture("venmo"))
        #expect(s.accountName == "Venmo @Jack-Example")
        #expect(s.balance == Decimal(string: "125.50"))
        #expect(s.transactions.count == 4)
        let dinner = s.transactions[0], rent = s.transactions[1], concert = s.transactions[2], transfer = s.transactions[3]
        #expect(dinner.amount == Decimal(string: "-24.50"))
        #expect(dinner.description == "Dinner, tacos 🌮")
        #expect(dinner.counterparty == "Sam Friend")
        #expect(!dinner.fundedExternally)
        #expect(rent.amount == 600 && rent.counterparty == "Alex Roommate")
        #expect(concert.fundedExternally && concert.note?.contains("Chase Visa") == true)
        #expect(transfer.category == "TRANSFER_OUT" && !transfer.pending)
        // 50 − 24.50 + 600 − 500 = 125.50 (the concert was card-funded, so it didn't touch the balance)
        #expect(50 + dinner.amount + rent.amount + transfer.amount == s.balance)
    }
}

@Suite struct PayPalTests {
    @Test func activity() throws {
        let s = try PayPalImporter.parse(fixture("paypal"))
        #expect(s.balance == Decimal(string: "104.51"))
        #expect(s.balanceAsOf == "2026-10-08")
        #expect(!s.transactions.contains { $0.externalID == "5EF23456CD789012I" }, "memo rows are skipped")
        let gadget = try #require(s.transactions.first { $0.externalID == "1AB23456CD789012E" })
        #expect(gadget.amount == Decimal(string: "-42.99"))
        #expect(gadget.fundedExternally)
        #expect(gadget.note == "USB-C Hub (funded by linked bank/card)")
        #expect(s.transactions.first { $0.externalID == "2BC23456CD789012F" }?.category == "TRANSFER_IN")
        #expect(s.transactions.first { $0.externalID == "4DE23456CD789012H" }?.fundedExternally == false)
    }

    @Test func detection() throws {
        #expect(StatementImporter.detect(try fixture("venmo")) == .venmo)
        #expect(StatementImporter.detect(try fixture("paypal")) == .paypal)
        #expect(throws: ImportError.self) { try StatementImporter.parse("a,b,c\n1,2,3\n") }
    }
}
