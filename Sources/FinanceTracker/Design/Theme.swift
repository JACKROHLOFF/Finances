import FinanceCore
import SwiftUI

// MARK: - Money

extension Decimal {
    func money(_ currency: String = "USD") -> String {
        formatted(.currency(code: currency))
    }

    /// "$1.2K" style, for tight spaces.
    func compactMoney() -> String {
        let d = doubleValue
        return abs(d) >= 10_000
            ? d.formatted(.currency(code: "USD").notation(.compactName).precision(.significantDigits(3)))
            : money()
    }
}

// MARK: - Days

extension Day {
    var date: Date? { Days.date(self) }

    /// "Today", "Yesterday", "Mon, Oct 12".
    var friendly: String {
        if self == Days.today { return "Today" }
        if self == Days.adding(-1, to: Days.today) { return "Yesterday" }
        guard let d = date else { return self }
        let sameYear = prefix(4) == Days.today.prefix(4)
        return sameYear
            ? d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
            : d.formatted(.dateTime.month(.abbreviated).day().year())
    }
}

extension Optional where Wrapped == Date {
    var relative: String {
        guard let self else { return "never" }
        if abs(self.timeIntervalSinceNow) < 60 { return "just now" }
        return self.formatted(.relative(presentation: .named))
    }
}

// MARK: - Categories

struct CategoryStyle {
    var name: String
    var symbol: String
    var color: Color

    static func of(_ category: String?) -> CategoryStyle {
        switch category ?? "UNCATEGORIZED" {
        case "FOOD_AND_DRINK": .init(name: "Food & Drink", symbol: "fork.knife", color: .orange)
        case "GENERAL_MERCHANDISE": .init(name: "Shopping", symbol: "bag.fill", color: .pink)
        case "TRANSPORTATION": .init(name: "Transportation", symbol: "car.fill", color: .blue)
        case "TRAVEL": .init(name: "Travel", symbol: "airplane", color: .teal)
        case "RENT_AND_UTILITIES": .init(name: "Rent & Utilities", symbol: "house.fill", color: .indigo)
        case "ENTERTAINMENT": .init(name: "Entertainment", symbol: "sparkles.tv.fill", color: .purple)
        case "PERSONAL_CARE": .init(name: "Personal Care", symbol: "heart.fill", color: .red)
        case "GENERAL_SERVICES": .init(name: "Services", symbol: "wrench.and.screwdriver.fill", color: .gray)
        case "MEDICAL": .init(name: "Medical", symbol: "cross.case.fill", color: .red)
        case "HOME_IMPROVEMENT": .init(name: "Home", symbol: "hammer.fill", color: .brown)
        case "LOAN_PAYMENTS": .init(name: "Loan & Card Payments", symbol: "creditcard.fill", color: .gray)
        case "BANK_FEES": .init(name: "Bank Fees", symbol: "building.columns.fill", color: .gray)
        case "GOVERNMENT_AND_NON_PROFIT": .init(name: "Government & Giving", symbol: "building.2.fill", color: .mint)
        case "PEER_TO_PEER": .init(name: "Sent to People", symbol: "person.2.fill", color: .cyan)
        case "TRANSFER_IN": .init(name: "Transfer In", symbol: "arrow.down.left", color: .gray)
        case "TRANSFER_OUT": .init(name: "Transfer Out", symbol: "arrow.up.right", color: .gray)
        case "INCOME": .init(name: "Income", symbol: "arrow.down.circle.fill", color: .green)
        default: .init(name: "Uncategorized", symbol: "questionmark", color: .secondary)
        }
    }
}

// MARK: - Account types

extension Account {
    /// Plaid's subtype the way people write it: "checking" → "Checking", "paypal" → "PayPal", "401k" → "401(k)".
    var subtypeLabel: String? {
        guard let raw = subtype?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        let spelled: [String: String] = [
            "paypal": "PayPal", "venmo": "Venmo", "cd": "CD", "hsa": "HSA", "fsa": "FSA", "ira": "IRA",
            "roth": "Roth IRA", "401k": "401(k)", "403b": "403(b)", "457b": "457(b)", "529": "529 Plan",
        ]
        return spelled[raw.lowercased()] ?? raw.capitalized
    }
}

// MARK: - Buckets (how accounts are grouped on Overview)

nonisolated enum Bucket: String, CaseIterable, Identifiable, Hashable, Sendable {
    case cash, credit, wallets, investments, loans, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cash: "Cash"
        case .credit: "Credit Cards"
        case .wallets: "Venmo & PayPal"
        case .investments: "Investments"
        case .loans: "Loans"
        case .other: "Other"
        }
    }

    var symbol: String {
        switch self {
        case .cash: "banknote.fill"
        case .credit: "creditcard.fill"
        case .wallets: "person.2.wave.2.fill"
        case .investments: "chart.line.uptrend.xyaxis"
        case .loans: "building.columns.fill"
        case .other: "square.stack.fill"
        }
    }

    var tint: Color {
        switch self {
        case .cash: .green
        case .credit: .orange
        case .wallets: .cyan
        case .investments: .indigo
        case .loans: .brown
        case .other: .gray
        }
    }

    var note: String? {
        switch self {
        case .cash: "Checking and savings. Debit card purchases draw from checking."
        case .credit: "Amount owed."
        case .wallets: "Venmo updates when you import a statement."
        default: nil
        }
    }

    var isLiability: Bool { self == .credit || self == .loans }

    static func of(_ a: Account) -> Bucket {
        switch a.kind {
        case .depository: .cash
        case .credit: .credit
        case .wallet: .wallets
        case .investment: .investments
        case .loan: .loans
        case .other: .other
        }
    }
}

// MARK: - Backdrop

/// A soft mesh of color for Liquid Glass to refract. Static — motion lives in the interactions.
struct Backdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        MeshGradient(
            width: 3, height: 3,
            points: [
                [0, 0], [0.55, 0], [1, 0],
                [0, 0.5], [0.45, 0.55], [1, 0.45],
                [0, 1], [0.6, 1], [1, 1],
            ],
            colors: dark
                ? [Color(red: 0.06, green: 0.08, blue: 0.14), Color(red: 0.08, green: 0.10, blue: 0.20), Color(red: 0.05, green: 0.11, blue: 0.13),
                   Color(red: 0.07, green: 0.12, blue: 0.16), Color(red: 0.10, green: 0.09, blue: 0.20), Color(red: 0.05, green: 0.10, blue: 0.12),
                   Color(red: 0.04, green: 0.06, blue: 0.10), Color(red: 0.06, green: 0.10, blue: 0.12), Color(red: 0.08, green: 0.07, blue: 0.14)]
                : [Color(red: 0.93, green: 0.95, blue: 1.00), Color(red: 0.90, green: 0.94, blue: 1.00), Color(red: 0.92, green: 0.98, blue: 0.97),
                   Color(red: 0.95, green: 0.95, blue: 1.00), Color(red: 0.97, green: 0.94, blue: 0.99), Color(red: 0.92, green: 0.97, blue: 0.99),
                   Color(red: 0.96, green: 0.97, blue: 1.00), Color(red: 0.93, green: 0.97, blue: 0.96), Color(red: 0.97, green: 0.95, blue: 0.97)]
        )
        .ignoresSafeArea()
    }
}
