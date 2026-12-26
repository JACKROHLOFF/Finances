import Foundation

/// PayPal activity CSV (paypal.com → Activity → Statements → Activity download → CSV).
/// Columns include Date (MM/DD/YYYY), Time, Name, Type, Status, Currency, Gross, Net,
/// Transaction ID, Item Title, Balance (running), Balance Impact (Debit/Credit/Memo).
public enum PayPalImporter {
    public static func looksLike(_ text: String) -> Bool {
        let head = text.prefix(2000).lowercased()
        return head.contains("transaction id") && head.contains("gross") && head.contains("name")
    }

    private static let fundingWords = ["deposit", "transfer", "withdraw", "bank", "funding", "add funds"]

    public static func parse(_ text: String, primaryCurrency: String = "USD") throws -> ParsedStatement {
        let rows = CSV.parse(text).filter { $0.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }
        guard let headerRow = rows.firstIndex(where: { $0.contains { $0.trimmingCharacters(in: .whitespaces).lowercased() == "transaction id" } })
        else { throw ImportError.invalid("Not a PayPal activity CSV (no “Transaction ID” column).") }
        let h = CSV.Header(rows[headerRow])
        guard let iDate = h["Date"], h["Net"] != nil || h["Gross"] != nil
        else { throw ImportError.invalid("PayPal CSV is missing Date or Gross/Net.") }
        let iAmount = h["Net"] ?? h["Gross"]
        let iTime = h["Time"], iName = h["Name"], iType = h["Type"], iStatus = h["Status"], iCurrency = h["Currency"]
        let iID = h["Transaction ID"], iBalance = h["Balance"], iImpact = h["Balance Impact"]
        let iItem = h["Item Title"], iSubject = h["Subject"]

        struct Row {
            var index: Int
            var day: Day
            var time: String
            var amount: Decimal
            var currency: String
            var balance: Decimal?
            var impact: String
            var funding: Bool
            var t: ImportedTransaction
            var stamp: String { "\(day) \(time)" }
        }
        var parsed: [Row] = []
        var warnings: [String] = []

        for (index, r) in rows[(headerRow + 1)...].enumerated() {
            guard let id = r[safe: iID], !id.isEmpty, let day = CSV.day(r[safe: iDate] ?? "") else { continue }
            guard let amount = CSV.money(r[safe: iAmount]) else {
                warnings.append("Skipped \(id): unreadable amount.")
                continue
            }
            let type = r[safe: iType] ?? ""
            let name = r[safe: iName] ?? ""
            let currency = (r[safe: iCurrency].flatMap { $0.isEmpty ? nil : $0 } ?? primaryCurrency).uppercased()
            let lowerType = type.lowercased()
            let funding = fundingWords.contains { lowerType.contains($0) } && !lowerType.contains("payment")
            let item = r[safe: iItem] ?? ""
            let subject = r[safe: iSubject] ?? ""

            var t = ImportedTransaction(
                externalID: id,
                day: day,
                description: name.isEmpty ? (type.isEmpty ? "PayPal" : type) : name,
                merchantName: !funding && amount < 0 && !name.isEmpty ? name : nil,
                counterparty: name.isEmpty ? nil : name,
                amount: amount
            )
            t.currency = currency
            t.category = funding ? (amount < 0 ? "TRANSFER_OUT" : "TRANSFER_IN") : nil
            t.categoryDetail = type.isEmpty ? nil : type
            t.paymentChannel = "paypal"
            t.pending = (r[safe: iStatus] ?? "").localizedCaseInsensitiveContains("pending")
            t.note = !item.isEmpty ? item : (!subject.isEmpty ? subject : nil)
            parsed.append(Row(index: index, day: day, time: r[safe: iTime] ?? "", amount: amount, currency: currency,
                              balance: CSV.money(r[safe: iBalance]), impact: r[safe: iImpact] ?? "", funding: funding, t: t))
        }

        // A purchase PayPal covered from a linked bank/card shows as a purchase (−X) plus a funding
        // row (+X) at the same timestamp. Flag it so it can be paired with the bank/card charge.
        let fundingKeys = Set(parsed.filter { $0.funding && $0.amount > 0 }.map { "\($0.stamp) \($0.amount)" })
        for i in parsed.indices where !parsed[i].funding && parsed[i].amount < 0 {
            if fundingKeys.contains("\(parsed[i].stamp) \(-parsed[i].amount)") {
                parsed[i].t.fundedExternally = true
                parsed[i].t.note = parsed[i].t.note.map { "\($0) (funded by linked bank/card)" } ?? "Funded by linked bank/card"
            }
        }

        // Latest running balance in the primary currency. Files can be newest-first or oldest-first.
        let isMemo = { (r: Row) in r.impact.localizedCaseInsensitiveContains("memo") }
        let candidates = parsed.filter { $0.balance != nil && $0.currency == primaryCurrency && !isMemo($0) }
        var balance: Decimal?
        var asOf: Day?
        if !candidates.isEmpty {
            let descending = parsed.count > 1 && parsed.first!.stamp > parsed.last!.stamp
            let latest = candidates.max { a, b in
                if a.stamp != b.stamp { return a.stamp < b.stamp }
                return descending ? a.index > b.index : a.index < b.index
            }!
            balance = latest.balance
            asOf = latest.day
        } else {
            warnings.append("No “Balance” values found, so the PayPal balance wasn’t updated.")
        }

        return ParsedStatement(
            source: .paypalCSV,
            institution: "PayPal",
            accountExternalID: "paypal-\(primaryCurrency)",
            accountName: "PayPal Balance",
            subtype: "paypal",
            balance: balance,
            balanceAsOf: asOf,
            currency: primaryCurrency,
            transactions: parsed.filter { !isMemo($0) }.map(\.t),
            warnings: warnings
        )
    }
}
