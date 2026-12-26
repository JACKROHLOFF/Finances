import Foundation

/// Amazon's own order-history export: amazon.com → Account → "Request Your Data" → Your Orders.
/// The ZIP contains `Retail.OrderHistory.1.csv` (Safari unzips it into Downloads automatically).
/// One row per item, with columns like:
///   "Order ID","Order Date","Currency","Unit Price","Total Owed","Product Name","Quantity",
///   "Payment Instrument Type","Order Status","Ship Date",…
/// Amazon charges the card per shipment, so items are grouped by ship date into expected charges.
public enum AmazonOrderImporter {
    public static func looksLike(_ text: String) -> Bool {
        let head = text.prefix(3000)
        return head.contains("Order ID") && head.contains("Product Name") && (head.contains("Total Owed") || head.contains("Total Amount"))
    }

    public static func parse(_ text: String) throws -> [ParsedOrder] {
        let rows = CSV.parse(text)
        guard let headerRow = rows.firstIndex(where: { $0.contains { $0.trimmingCharacters(in: .whitespaces) == "Order ID" } })
        else { throw ImportError.invalid("Not an Amazon order history file (no “Order ID” column).") }
        let h = CSV.Header(rows[headerRow])
        guard let iOrder = h["Order ID"], let iDate = h["Order Date"], let iName = h["Product Name"]
        else { throw ImportError.invalid("Amazon order history is missing Order ID, Order Date, or Product Name.") }
        let iTotal = h["Total Owed"] ?? h["Total Amount"]
        let iQty = h["Quantity"], iPrice = h["Unit Price"], iShip = h["Ship Date"]
        let iPay = h["Payment Instrument Type"] ?? h["Payment Method Type"], iStatus = h["Order Status"]

        struct Acc { var day: Day; var items: [OrderItem] = []; var total: Decimal = 0; var shipments: [String: Decimal] = [:]; var payment: String? }
        var orders: [String: Acc] = [:]
        var order: [String] = []

        for r in rows[(headerRow + 1)...] {
            guard let id = r[safe: iOrder], !id.isEmpty, let day = CSV.day(r[safe: iDate] ?? "") else { continue }
            if (r[safe: iStatus] ?? "").localizedCaseInsensitiveContains("cancel") { continue }
            let owed = CSV.money(r[safe: iTotal]) ?? 0
            let qty = Int(r[safe: iQty] ?? "") ?? 1
            let ship = CSV.day(r[safe: iShip] ?? "") ?? day
            if orders[id] == nil { orders[id] = Acc(day: day); order.append(id) }
            orders[id]!.items.append(OrderItem(title: r[safe: iName] ?? "Item", quantity: qty, price: CSV.money(r[safe: iPrice])))
            orders[id]!.total += owed
            orders[id]!.shipments[ship, default: 0] += owed
            if orders[id]!.payment == nil, let p = r[safe: iPay], !p.isEmpty, p != "Not Available" { orders[id]!.payment = p }
        }

        return order.compactMap { (id: String) -> ParsedOrder? in
            guard let a = orders[id] else { return nil }
            let charges = a.shipments.sorted { $0.key < $1.key }.map { $0.value.rounded() }.filter { $0 > 0 }
            return ParsedOrder(retailer: .amazon, orderNumber: id, day: a.day, total: a.total.rounded(),
                               items: a.items, charges: charges, paymentHint: a.payment)
        }
    }
}

public extension FinanceStore {
    struct FileImportResult: Sendable {
        public var summary: String
        public var warnings: [String]
    }

    /// Imports any supported file: Venmo statement, PayPal activity, or Amazon order history.
    func importFile(text: String) throws -> FileImportResult {
        if AmazonOrderImporter.looksLike(text) {
            let orders = try AmazonOrderImporter.parse(text)
            for o in orders { upsertOrder(o) }
            let matched = matchOrders()
            return FileImportResult(summary: "Amazon: \(orders.count) orders, \(matched) matched to card charges", warnings: [])
        }
        let parsed = try StatementImporter.parse(text)
        let r = importStatement(parsed)
        var summary = "\(r.institution): \(r.imported) transactions"
        if let balance = r.balance { summary += ", balance \(balance.formatted(.currency(code: "USD")))" }
        if r.matched > 0 { summary += ", \(r.matched) matched to your bank/card" }
        return FileImportResult(summary: summary, warnings: r.warnings)
    }
}
