import Foundation

/// A decoded email: just the parts the parsers need.
public struct EmailMessage: Sendable {
    public var id: String
    public var from: String
    public var subject: String
    public var date: Date
    public var text: String

    public init(id: String, from: String, subject: String, date: Date, text: String) {
        self.id = id
        self.from = from
        self.subject = subject
        self.date = date
        self.text = text
    }
}

public enum ParsedEmail: Sendable, Equatable {
    case order(ParsedOrder)
    case wallet(ParsedWalletPayment)
}

/// Reads order confirmations, shipment notices, and payment notifications. Retailers change their
/// email templates, so every pattern is deliberately loose and anything unrecognized is skipped —
/// never guessed. Marketing email from the same senders yields nil.
public enum ReceiptParser {
    public static func sender(of m: EmailMessage) -> ReceiptSender? {
        let from = m.from.lowercased()
        return ReceiptSender.allCases.first { from.contains("@\($0.domain)") || from.contains(".\($0.domain)") }
    }

    public static func parse(_ m: EmailMessage) -> ParsedEmail? {
        switch sender(of: m) {
        case .amazon: amazon(m).map(ParsedEmail.order)
        case .target: target(m).map(ParsedEmail.order)
        case .walmart: walmart(m).map(ParsedEmail.order)
        case .venmo: venmo(m).map(ParsedEmail.wallet)
        case .paypal: paypal(m).map(ParsedEmail.wallet)
        case nil: nil
        }
    }

    // MARK: Retailers

    static func amazon(_ m: EmailMessage) -> ParsedOrder? {
        let all = m.subject + "\n" + m.text
        guard let number = first(#"\b(\d{3}-\d{7}-\d{7})\b"#, in: all) else { return nil }
        let subject = m.subject
        let isShipment = subject.range(of: #"^(Shipped|Your Amazon\.com order .* has shipped|Your package)"#, options: [.regularExpression, .caseInsensitive]) != nil
        var items: [OrderItem] = []
        // "Ordered: "USB-C Hub, 7-in-1…" and 2 more items" / "Your Amazon.com order of "X"."
        if let title = first(#"(?:Ordered|Shipped|Delivered):\s*[“"](.+?)[”"]"#, in: subject)
            ?? first(#"order of\s*[“"](.+?)[”"]"#, in: subject) {
            items.append(OrderItem(title: title.trimmingCharacters(in: CharacterSet(charactersIn: ".… "))))
            if let more = first(#"and (\d+) more item"#, in: subject), let n = Int(more) {
                items += Array(repeating: OrderItem(title: "Other item"), count: n)
            }
        }
        let total = money(after: ["Order Total", "Grand Total", "Shipment Total", "Total"], in: m.text)
        guard total != nil || !items.isEmpty else { return nil }
        return ParsedOrder(retailer: .amazon, orderNumber: number, day: Days.day(m.date),
                           total: isShipment ? nil : total, items: isShipment ? [] : items,
                           charges: isShipment ? (total.map { [$0] } ?? []) : [],
                           paymentHint: first(#"((?:Visa|Mastercard|American Express|Amex|Discover)[^\n]{0,20}\d{4})"#, in: m.text))
    }

    static func target(_ m: EmailMessage) -> ParsedOrder? {
        guard let number = first(#"Order\s*(?:number|#|no\.?)?\s*:?\s*#?\s*(\d{9,16})"#, in: m.subject + "\n" + m.text),
              let total = money(after: ["Order total", "Total charged", "Total"], in: m.text)
        else { return nil }
        return ParsedOrder(retailer: .target, orderNumber: number, day: Days.day(m.date), total: total,
                           items: lineItems(in: m.text), paymentHint: card(in: m.text))
    }

    static func walmart(_ m: EmailMessage) -> ParsedOrder? {
        guard let number = first(#"Order\s*(?:number|#|no\.?)?\s*:?\s*#?\s*(\d[\d-]{8,20}\d)"#, in: m.subject + "\n" + m.text),
              let total = money(after: ["Order total", "Total charged", "Total"], in: m.text)
        else { return nil }
        return ParsedOrder(retailer: .walmart, orderNumber: number.replacingOccurrences(of: "-", with: ""), day: Days.day(m.date),
                           total: total, items: lineItems(in: m.text), paymentHint: card(in: m.text))
    }

    // MARK: Wallets

    static func venmo(_ m: EmailMessage) -> ParsedWalletPayment? {
        let s = m.subject
        var who: String?
        var amount: Decimal?
        var sign: Decimal = 1
        if let r = groups(#"^You paid (.+?) \$([\d,]+\.\d{2})"#, in: s) { who = r[0]; amount = CSV.money(r[1]); sign = -1 }
        else if let r = groups(#"^(.+?) paid you \$([\d,]+\.\d{2})"#, in: s) { who = r[0]; amount = CSV.money(r[1]) }
        else if let r = groups(#"^You completed (.+?)'s (?:charge )?request"#, in: s) { who = r[0]; sign = -1 }
        else if let r = groups(#"^(.+?) (?:completed|paid) your (?:\$[\d,.]+ )?(?:charge )?request"#, in: s) { who = r[0] }
        else { return nil }
        if amount == nil { amount = first(#"\$([\d,]+\.\d{2})"#, in: m.text).flatMap(CSV.money) }
        guard let amount, amount > 0 else { return nil }
        let id = first(#"(?:Transaction|Payment) ID[:#\s]*(\d{6,})"#, in: m.text)
        let lower = m.text.lowercased()
        let external = sign < 0 && !lower.contains("venmo balance")
            && ["visa", "mastercard", "amex", "american express", "discover", "bank", "debit card", "••", "ending in"].contains { lower.contains($0) }
        return ParsedWalletPayment(service: .venmo, externalID: id ?? "email:\(m.id)", day: Days.day(m.date),
                                   amount: sign * amount, counterparty: who, note: note(in: m.text, after: who),
                                   fundedExternally: external)
    }

    static func paypal(_ m: EmailMessage) -> ParsedWalletPayment? {
        let s = m.subject
        var who: String?
        var sign: Decimal
        if let r = groups(#"(?:Receipt for your payment to|You sent (?:a payment|\$[\d,.]+ USD) to|You paid) (.+?)(?:\s*$|\s+\$)"#, in: s) { who = r[0]; sign = -1 }
        else if let r = groups(#"(?:You've got money|You received a payment|(.+?) sent you \$)"#, in: s) { who = r.first(where: { !$0.isEmpty }); sign = 1 }
        else { return nil }
        guard let amount = first(#"\$([\d,]+\.\d{2})\s*USD"#, in: s + "\n" + m.text).flatMap(CSV.money) ?? first(#"\$([\d,]+\.\d{2})"#, in: m.text).flatMap(CSV.money),
              amount > 0 else { return nil }
        if who == nil { who = first(#"(?:from|From)\s+([A-Z][^\n]{1,40})"#, in: m.text) }
        let id = first(#"Transaction ID[:\s]*([A-Z0-9]{12,20})"#, in: m.text)
        let fundingLine = first(#"(?:Paid with|Funding source|Payment method)[:\s]*([^\n]+)"#, in: m.text)?.lowercased() ?? ""
        let external = sign < 0 && !fundingLine.isEmpty && !fundingLine.contains("paypal balance")
        return ParsedWalletPayment(service: .paypal, externalID: id ?? "email:\(m.id)", day: Days.day(m.date),
                                   amount: sign * amount, counterparty: who?.trimmingCharacters(in: .whitespaces),
                                   note: nil, fundedExternally: external)
    }

    // MARK: Helpers

    static func first(_ pattern: String, in text: String) -> String? {
        groups(pattern, in: text)?.first
    }

    /// Capture groups of the first match (empty strings for groups that didn't participate).
    static func groups(_ pattern: String, in text: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .anchorsMatchLines]),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        if m.numberOfRanges == 1 { return [String(text[Range(m.range, in: text)!])] }
        return (1..<m.numberOfRanges).map { i in
            Range(m.range(at: i), in: text).map { String(text[$0]).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        }
    }

    /// The amount after the first label found, in label priority order. Tolerates line breaks and
    /// tags-turned-whitespace between label and value.
    static func money(after labels: [String], in text: String) -> Decimal? {
        for label in labels {
            // (?<![A-Za-z]) so "Total" never matches inside "Subtotal".
            let pattern = #"(?<![A-Za-z])"# + NSRegularExpression.escapedPattern(for: label) + #"\s*:?\s*(?:USD\s*)?\$\s?([\d,]+\.\d{2})"#
            if let v = first(pattern, in: text).flatMap(CSV.money) { return v }
        }
        return nil
    }

    static func card(in text: String) -> String? {
        first(#"((?:Visa|Mastercard|American Express|Amex|Discover|Target (?:Circle )?Card|RedCard|Capital One)[^\n]{0,24}?\d{4})"#, in: text)
    }

    /// "2 x Paper towels $12.99" / "Qty: 1 … $4.49" style lines.
    static func lineItems(in text: String) -> [OrderItem] {
        guard let re = try? NSRegularExpression(pattern: #"^\s*(?:(\d{1,3})\s*[x×]\s+)?([A-Za-z][^\n$]{3,80}?)\s+\$([\d,]+\.\d{2})\s*$"#, options: [.anchorsMatchLines]) else { return [] }
        let skip = ["total", "subtotal", "tax", "shipping", "delivery", "savings", "discount", "tip", "fee", "paid", "balance", "charged"]
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m in
            guard let titleRange = Range(m.range(at: 2), in: text), let priceRange = Range(m.range(at: 3), in: text) else { return nil }
            let title = String(text[titleRange]).trimmingCharacters(in: .whitespaces)
            guard !skip.contains(where: { title.lowercased().contains($0) }) else { return nil }
            let qty = Range(m.range(at: 1), in: text).flatMap { Int(text[$0]) } ?? 1
            return OrderItem(title: title, quantity: qty, price: CSV.money(String(text[priceRange])))
        }
    }

    /// Venmo puts the payment note on its own line near the top.
    static func note(in text: String, after who: String?) -> String? {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let boring = ["you paid", "paid you", "venmo", "transaction", "payment", "$", "see transaction", "privacy", "help", "completed", "request"]
        return lines.prefix(12).first { line in
            line.count <= 80 && !boring.contains { line.lowercased().contains($0) } && line != who
        }
    }
}
