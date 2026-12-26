import Foundation

/// Venmo has no consumer API and isn't reliably available through Plaid, so we import the
/// official statement CSV (venmo.com → Statements → Download CSV).
///
/// A few preamble lines, then a header like:
///   ,ID,Datetime,Type,Status,Note,From,To,Amount (total),…,Funding Source,Destination,
///   Beginning Balance,Ending Balance,…
/// Beginning/Ending Balance appear on their own summary rows.
public enum VenmoImporter {
    public static func looksLike(_ text: String) -> Bool {
        let head = text.prefix(4000)
        return head.contains("Datetime") && head.contains("Amount (total)")
    }

    public static func parse(_ text: String) throws -> ParsedStatement {
        let rows = CSV.parse(text)
        guard let headerRow = rows.firstIndex(where: { r in
            r.contains { $0.trimmingCharacters(in: .whitespaces) == "ID" } && r.contains { $0.trimmingCharacters(in: .whitespaces) == "Datetime" }
        }) else { throw ImportError.invalid("Not a Venmo statement (no ID/Datetime header).") }

        let preamble = rows[..<headerRow].flatMap { $0 }.joined(separator: " ")
        var handle: String?
        if let open = preamble.range(of: "(@"), let close = preamble[open.upperBound...].firstIndex(of: ")") {
            handle = "@" + preamble[open.upperBound..<close].trimmingCharacters(in: .whitespaces)
        }

        let h = CSV.Header(rows[headerRow])
        guard let iAmount = h["Amount (total)"] else { throw ImportError.invalid("Venmo CSV is missing “Amount (total)”.") }
        let iID = h["ID"], iDate = h["Datetime"], iType = h["Type"], iStatus = h["Status"], iNote = h["Note"]
        let iFrom = h["From"], iTo = h["To"], iFunding = h["Funding Source"], iDest = h["Destination"], iEnd = h["Ending Balance"]

        var transactions: [ImportedTransaction] = []
        var warnings: [String] = []
        var endingBalance: Decimal?
        var lastDay: Day?

        for r in rows[(headerRow + 1)...] {
            if let end = CSV.money(r[safe: iEnd]) { endingBalance = end }
            guard let id = r[safe: iID], !id.isEmpty, let datetime = r[safe: iDate], !datetime.isEmpty else { continue }
            guard let amount = CSV.money(r[safe: iAmount]) else {
                warnings.append("Skipped \(id): unreadable amount “\(r[safe: iAmount] ?? "")”.")
                continue
            }
            let type = r[safe: iType] ?? ""
            let status = r[safe: iStatus] ?? ""
            let from = r[safe: iFrom].flatMap { $0.isEmpty ? nil : $0 }
            let to = r[safe: iTo].flatMap { $0.isEmpty ? nil : $0 }
            let funding = r[safe: iFunding] ?? ""
            let destination = r[safe: iDest] ?? ""
            let note = r[safe: iNote] ?? ""
            let day = String(datetime.prefix(10))
            if lastDay == nil || day > lastDay! { lastDay = day }

            let isTransfer = type.localizedCaseInsensitiveContains("transfer")
            let fundedExternally = amount < 0 && !funding.isEmpty && !funding.localizedCaseInsensitiveContains("venmo balance")
            let counterparty = amount < 0 ? to : from

            var t = ImportedTransaction(
                externalID: id,
                day: day,
                description: isTransfer ? type + (destination.isEmpty ? "" : " → \(destination)") : (note.isEmpty ? (type.isEmpty ? "Venmo" : type) : note),
                merchantName: type.localizedCaseInsensitiveContains("merchant") ? counterparty : nil,
                counterparty: isTransfer ? nil : counterparty,
                amount: amount
            )
            t.category = isTransfer ? (amount < 0 ? "TRANSFER_OUT" : "TRANSFER_IN") : "PEER_TO_PEER"
            t.categoryDetail = type.isEmpty ? nil : type
            t.paymentChannel = "venmo"
            t.pending = !(status.localizedCaseInsensitiveContains("complete") || status.localizedCaseInsensitiveContains("issued"))
            t.note = fundedExternally ? "Funded by \(funding)" : nil
            t.fundedExternally = fundedExternally
            transactions.append(t)
        }

        if endingBalance == nil { warnings.append("No “Ending Balance” found, so the Venmo balance wasn’t updated.") }

        return ParsedStatement(
            source: .venmoCSV,
            institution: "Venmo",
            accountExternalID: handle ?? "venmo",
            accountName: handle.map { "Venmo \($0)" } ?? "Venmo",
            subtype: "venmo",
            balance: endingBalance,
            balanceAsOf: lastDay,
            currency: "USD",
            transactions: transactions,
            warnings: warnings
        )
    }
}
