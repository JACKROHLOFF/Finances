#if DEBUG
import AppKit
import FinanceCore
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Debug builds only: `FT_DEMO=overview|activity|accounts|lock|onboarding` launches with fake
/// sample data held in memory. It never reads or writes the real vault. Used for screenshots
/// (see scripts/screenshots.sh).
///
///   FT_DEMO_BUCKET=cash|credit|wallets   open that group on Overview
///   FT_DEMO_BUCKET_DELAY=2               …after this many seconds, animated (pair with FT_DEMO_SETTLE)
///   FT_DEMO_SETTLE=2.5                   seconds to wait before capturing
///   FT_DEMO_INSPECT=1                    select the latest transaction in Activity (opens the inspector)
///   FT_DEMO_APPEARANCE=light|dark        force an appearance, independent of the system setting
///   FT_DEMO_SNAPSHOT=/path/shot.png      capture the window once it settles, then quit
enum Demo {
    private static var env: [String: String] { ProcessInfo.processInfo.environment }
    static var mode: String? { env["FT_DEMO"] }
    static var openBucket: Bucket? { env["FT_DEMO_BUCKET"].flatMap(Bucket.init(rawValue:)) }
    static var inspect: Bool { env["FT_DEMO_INSPECT"] == "1" }
    /// Opens `FT_DEMO_BUCKET` this many seconds after launch, animated, to capture the morph mid-flight.
    static var bucketDelay: Double { Double(env["FT_DEMO_BUCKET_DELAY"] ?? "") ?? 0 }

    static var appearance: NSAppearance? {
        switch env["FT_DEMO_APPEARANCE"] {
        case "dark": NSAppearance(named: .darkAqua)
        case "light": NSAppearance(named: .aqua)
        default: nil
        }
    }

    /// Captures this app's main window to `FT_DEMO_SNAPSHOT`, then quits.
    ///
    /// The image comes from the window server, so Liquid Glass, materials, and vibrancy look exactly as
    /// they do on screen. It uses ScreenCaptureKit's current-process content, which covers only this
    /// app's own windows and so needs no Screen Recording permission.
    static func snapshotIfRequested() {
        guard let path = env["FT_DEMO_SNAPSHOT"] else { return }
        let settle = Double(env["FT_DEMO_SETTLE"] ?? "") ?? 2.5
        Task {
            try? await Task.sleep(for: .seconds(settle))
            do {
                try await capture(to: URL(fileURLWithPath: path))
                NSApp.terminate(nil)
            } catch {
                FileHandle.standardError.write(Data("FT_DEMO_SNAPSHOT failed: \(error)\n".utf8))
                exit(1)
            }
        }
    }

    private static func capture(to url: URL) async throws {
        let content = try await SCShareableContent.currentProcess
        guard let window = content.windows
            .filter({ $0.windowLayer == 0 && $0.frame.width > 200 })
            .max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })
        else { throw AppError("No window to capture") }

        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int(filter.contentRect.width * scale)
        config.height = Int(filter.contentRect.height * scale)
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)

        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw AppError("Can't write \(url.path)")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw AppError("Can't write \(url.path)") }
    }

    static func ledger() -> Ledger {
        let store = FinanceStore()
        var rng = SeededGenerator(seed: 7)
        let today = Days.today

        // Plaid synced everything a few minutes ago; Venmo is only as fresh as the last statement imported.
        let synced = Date().addingTimeInterval(-420), statement = Date().addingTimeInterval(-2 * 86_400)
        func connection(_ name: String, _ source: ConnectionSource = .plaid) -> UUID {
            var c = Connection(source: source, institutionName: name)
            c.lastSyncedAt = source == .plaid ? synced : statement
            return store.addConnection(c).id
        }
        let chase = connection("Chase"), ally = connection("Ally Bank"), amex = connection("American Express")
        let venmo = connection("Venmo", .venmoCSV), paypal = connection("PayPal")

        func account(_ conn: UUID, _ id: String, _ name: String, _ mask: String?, _ kind: AccountKind, _ subtype: String,
                     _ balance: Decimal, limit: Decimal? = nil, asOf: Date = synced) -> UUID {
            store.upsertAccount(connectionID: conn, .init(externalID: id, name: name, mask: mask, kind: kind, subtype: subtype,
                                                          currentBalance: balance, availableBalance: kind == .credit ? nil : balance,
                                                          creditLimit: limit, balanceAsOf: asOf))
        }
        let checking = account(chase, "chk", "Total Checking", "4821", .depository, "checking", 6_284.17)
        let savings = account(ally, "sav", "Online Savings", "0937", .depository, "savings", 18_450.00)
        let sapphire = account(chase, "cc1", "Sapphire Preferred", "7702", .credit, "credit card", 1_312.48, limit: 12_000)
        let gold = account(amex, "cc2", "Gold Card", "1004", .credit, "credit card", 846.20, limit: 15_000)
        let venmoAcct = account(venmo, "@jack", "Venmo @jack", nil, .wallet, "venmo", 212.50, asOf: statement)
        let paypalAcct = account(paypal, "pp", "PayPal Balance", nil, .wallet, "paypal", 104.51)

        // Six months of daily balances, run backward from today's through a believable calendar:
        // paychecks every other Friday, rent, a monthly move to savings, card payments, and everyday
        // spending. The chart gets the sawtooth that real accounts have instead of a smooth curve.
        var balance: [UUID: Double] = [checking: 6_284.17, savings: 18_450, sapphire: 1_312.48, gold: 846.20, venmoAcct: 212.50, paypalAcct: 104.51]
        var snapshots: [BalanceSnapshot] = []
        let alreadyRecorded = Set(store.ledger.snapshots.map { "\($0.accountID)|\($0.day)" })
        for back in 1...180 {
            // Undo day (back − 1)'s activity to get the balance at the end of day `back`.
            let d = back - 1
            var change: [UUID: Double] = [:]
            if d % 14 == 3 { change[checking, default: 0] += 3_412.55 }                       // payroll
            if d % 30 == 5 { change[checking, default: 0] -= 2_150 }                          // rent
            if d % 30 == 8 { change[checking, default: 0] -= 600; change[savings, default: 0] += 600 }
            if d % 30 == 12 {                                                                 // pay the Sapphire
                let paid = Double.random(in: 2_100...2_700, using: &rng)
                change[checking, default: 0] -= paid; change[sapphire, default: 0] -= paid
            }
            if d % 30 == 19 {                                                                 // pay the Gold Card
                let paid = Double.random(in: 850...1_250, using: &rng)
                change[checking, default: 0] -= paid; change[gold, default: 0] -= paid
            }
            if d % 30 == 0 { change[savings, default: 0] += (balance[savings] ?? 0) * 0.0035 } // interest
            // Everyday spending roughly matches the card payments, so net worth grows about $700 a month.
            change[checking, default: 0] -= Double.random(in: 0...70, using: &rng)
            change[sapphire, default: 0] += Double.random(in: 0...160, using: &rng)
            change[gold, default: 0] += Double.random(in: 0...70, using: &rng)
            if d % 9 == 2 { change[venmoAcct, default: 0] -= Double.random(in: 18...46, using: &rng) }
            if d % 11 == 6 { change[venmoAcct, default: 0] += 64.20 }
            if d % 30 == 4 { change[paypalAcct, default: 0] -= 11.99 }
            for (id, delta) in change { balance[id] = max(0, (balance[id] ?? 0) - delta) }

            let day = Days.adding(-back, to: today)
            for (id, value) in balance where !alreadyRecorded.contains("\(id)|\(day)") {
                snapshots.append(BalanceSnapshot(accountID: id, day: day, current: Decimal(value).rounded()))
            }
        }

        let merchants: [(String, String, ClosedRange<Double>, UUID)] = [
            ("Trader Joe's", "FOOD_AND_DRINK", 28...96, sapphire), ("Sweetgreen", "FOOD_AND_DRINK", 13...19, gold),
            ("Blue Bottle Coffee", "FOOD_AND_DRINK", 5...9, gold), ("Amazon", "GENERAL_MERCHANDISE", 12...140, sapphire),
            ("Target", "GENERAL_MERCHANDISE", 18...90, checking), ("Uber", "TRANSPORTATION", 11...38, sapphire),
            ("Shell", "TRANSPORTATION", 38...62, checking), ("Netflix", "ENTERTAINMENT", 15.49...15.49, gold),
            ("Spotify", "ENTERTAINMENT", 11.99...11.99, paypalAcct), ("Equinox", "PERSONAL_CARE", 185...185, sapphire),
            ("PG&E", "RENT_AND_UTILITIES", 84...131, checking), ("Delta", "TRAVEL", 220...480, sapphire),
        ]
        var n = 0
        func tx(_ account: UUID, _ day: Day, _ title: String, _ amount: Decimal, _ category: String?, who: String? = nil, note: String? = nil, merchant: Bool = true) {
            n += 1
            // Card descriptors are upper case; a Venmo note is whatever the person typed.
            var t = ImportedTransaction(externalID: "demo-\(n)", day: day, description: merchant ? title.uppercased() : title,
                                        merchantName: merchant ? title : nil, counterparty: who, amount: amount)
            t.category = category
            t.note = note
            t.pending = day == today && n % 3 == 0
            store.upsertTransaction(accountID: account, t)
        }
        for back in 0..<62 {
            let day = Days.adding(-back, to: today)
            for _ in 0..<Int.random(in: 0...3, using: &rng) {
                let m = merchants[Int.random(in: 0..<merchants.count, using: &rng)]
                tx(m.3, day, m.0, -Decimal(Double.random(in: m.2, using: &rng)).rounded(), m.1)
            }
            if back % 14 == 3 { tx(checking, day, "Payroll — Acme Corp", 3_412.55, "INCOME") }
            if back % 30 == 5 { tx(checking, day, "Rent — Parkline Apartments", -2_150, "RENT_AND_UTILITIES") }
            if back % 9 == 2 { tx(venmoAcct, day, "Dinner 🍜", -Decimal(Double.random(in: 18...46, using: &rng)).rounded(), "PEER_TO_PEER", who: "Sam Rivera", merchant: false) }
            if back % 11 == 6 { tx(venmoAcct, day, "Utilities split", 64.20, "PEER_TO_PEER", who: "Alex Kim", merchant: false) }
        }
        tx(paypalAcct, Days.adding(-4, to: today), "Etsy — Ceramic Studio", -38.00, "GENERAL_MERCHANDISE", note: "Mug set for Mom")

        // One Amazon charge with the order behind it, to show order matching.
        if let amazon = store.ledger.transactions.first(where: { $0.merchantName == "Amazon" }) {
            store.upsertOrder(ParsedOrder(retailer: .amazon, orderNumber: "112-4826193-5517403", day: Days.adding(-1, to: amazon.day),
                                          total: -amazon.amount, items: [
                                              OrderItem(title: "Anker USB-C Hub, 7-in-1", price: 24.99),
                                              OrderItem(title: "Paper Towels, 6 Rolls", quantity: 2, price: 12.50),
                                              OrderItem(title: "AAA Batteries, 24 Pack", price: 14.49),
                                          ], charges: [-amazon.amount], paymentHint: "Visa - 7702"))
            store.matchOrders()
        }

        var ledger = store.ledger
        ledger.snapshots.append(contentsOf: snapshots)
        ledger.settings.lastSyncAt = Date().addingTimeInterval(-420)
        ledger.settings.plaidClientID = "demo"
        ledger.settings.plaidSecret = "demo"
        return ledger
    }
}

/// Deterministic randomness so screenshots are stable run to run.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
#endif
