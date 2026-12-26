import Foundation

/// A calendar day, `yyyy-MM-dd`. Banks report dates, not instants, so we keep them as days.
public typealias Day = String

public enum Days {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    public static func day(_ date: Date, in timeZone: TimeZone = .current) -> Day {
        let f = formatter.copy() as! DateFormatter
        f.timeZone = timeZone
        return f.string(from: date)
    }

    public static var today: Day { day(Date()) }

    public static func date(_ day: Day) -> Date? {
        let f = formatter.copy() as! DateFormatter
        f.timeZone = .current
        return f.date(from: day)
    }

    public static func adding(_ days: Int, to day: Day) -> Day {
        guard let d = date(day), let r = Calendar.current.date(byAdding: .day, value: days, to: d) else { return day }
        return Days.day(r)
    }

    public static func monthStart(of day: Day) -> Day { String(day.prefix(8)) + "01" }
}

// MARK: - Ledger

public enum ConnectionSource: String, Codable, Sendable {
    case plaid, venmoCSV, paypalCSV, manual
}

public enum ConnectionStatus: String, Codable, Sendable {
    case ok, needsReauth, error
}

public struct Connection: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var source: ConnectionSource
    public var institutionName: String
    public var institutionID: String?
    public var plaidItemID: String?
    /// Plaid access token. Only ever stored inside the encrypted ledger.
    public var accessToken: String?
    public var syncCursor: String?
    public var status: ConnectionStatus = .ok
    public var statusDetail: String?
    public var lastSyncedAt: Date?
    public var createdAt = Date()

    public init(source: ConnectionSource, institutionName: String) {
        self.source = source
        self.institutionName = institutionName
    }
}

public enum AccountKind: String, Codable, Sendable, CaseIterable {
    case depository, credit, loan, investment, wallet, other

    public var isLiability: Bool { self == .credit || self == .loan }
}

public struct Account: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var connectionID: UUID
    public var externalID: String
    public var name: String
    public var officialName: String?
    public var mask: String?
    public var kind: AccountKind
    /// checking, savings, credit card, venmo, paypal, …
    public var subtype: String?
    /// For depository/wallet: money you have. For credit/loan: money you owe (positive).
    public var currentBalance: Decimal?
    public var availableBalance: Decimal?
    public var creditLimit: Decimal?
    public var currency = "USD"
    public var balanceAsOf: Date?
    public var hidden = false

    public init(connectionID: UUID, externalID: String, name: String, kind: AccountKind) {
        self.connectionID = connectionID
        self.externalID = externalID
        self.name = name
        self.kind = kind
    }

    public var displayName: String { mask.map { "\(name) ••\($0)" } ?? name }
}

public struct BalanceSnapshot: Codable, Hashable, Sendable {
    public var accountID: UUID
    public var day: Day
    public var current: Decimal

    public init(accountID: UUID, day: Day, current: Decimal) {
        self.accountID = accountID
        self.day = day
        self.current = current
    }
}

public struct LedgerTransaction: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var accountID: UUID
    public var externalID: String
    public var day: Day
    public var authorizedDay: Day?
    public var description: String
    public var merchantName: String?
    public var counterparty: String?
    /// NEGATIVE = money left the account (purchase, payment sent).
    /// POSITIVE = money came in (deposit, refund, payment received, card payment).
    public var amount: Decimal
    public var currency = "USD"
    /// Plaid personal-finance category, e.g. FOOD_AND_DRINK, TRANSFER_OUT, PEER_TO_PEER.
    public var category: String?
    public var categoryDetail: String?
    public var paymentChannel: String?
    public var pending = false
    public var note: String?
    /// A Venmo/PayPal payment paid from a linked bank or card.
    public var fundedExternally = false
    /// The other half of a Venmo/PayPal ↔ bank/card pair.
    public var matchedTransactionID: UUID?
    public var excludeFromSpending = false
    /// The retailer order this charge paid for (Amazon, Target, Walmart).
    public var orderID: UUID?

    public init(accountID: UUID, externalID: String, day: Day, description: String, amount: Decimal) {
        self.accountID = accountID
        self.externalID = externalID
        self.day = day
        self.description = description
        self.amount = amount
    }

    public var title: String { merchantName ?? description }
}

public enum PlaidEnvironment: String, Codable, Sendable, CaseIterable {
    case sandbox, production

    /// Plaid access tokens name the environment that issued them: "access-sandbox-…".
    public init?(accessToken: String) {
        let parts = accessToken.split(separator: "-")
        guard parts.count > 2, parts[0] == "access" else { return nil }
        self.init(rawValue: String(parts[1]))
    }
}

public struct LedgerSettings: Codable, Hashable, Sendable {
    public var plaidClientID: String?
    public var plaidSecret: String?
    public var plaidEnvironment: PlaidEnvironment = .sandbox
    public var realtimeBalances = false
    public var lastSyncAt: Date?

    // Gmail receipts sync (opt-in). New fields are optional so older vaults still decode.
    public var gmailClientID: String?
    /// OAuth refresh token for gmail.readonly. Only ever stored inside the encrypted ledger.
    public var gmailRefreshToken: String?
    public var gmailAccount: String?
    public var gmailLastSyncAt: Date?
    /// Which senders to read receipts from; nil means all of them.
    public var receiptSources: [String]?

    public init() {}

    public var gmailConnected: Bool { gmailRefreshToken != nil && gmailClientID != nil }

    public func receiptsEnabled(_ source: ReceiptSender) -> Bool {
        receiptSources.map { $0.contains(source.rawValue) } ?? true
    }

    public var plaidConfigured: Bool { !(plaidClientID ?? "").isEmpty && !(plaidSecret ?? "").isEmpty }
}

/// Everything the app knows. Serialized, then sealed with AES-GCM as a single blob.
public struct Ledger: Codable, Sendable {
    public var version = 2
    public var settings = LedgerSettings()
    public var connections: [Connection] = []
    public var accounts: [Account] = []
    public var snapshots: [BalanceSnapshot] = []
    public var transactions: [LedgerTransaction] = []
    /// Retailer orders (Amazon, Target, Walmart) from receipts and exports, matched to card charges.
    public var orders: [Order] = []

    public init() {}

    enum CodingKeys: String, CodingKey {
        case version, settings, connections, accounts, snapshots, transactions, orders
    }

    /// Tolerates fields added in later versions so an older vault always opens.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        settings = try c.decodeIfPresent(LedgerSettings.self, forKey: .settings) ?? LedgerSettings()
        connections = try c.decodeIfPresent([Connection].self, forKey: .connections) ?? []
        accounts = try c.decodeIfPresent([Account].self, forKey: .accounts) ?? []
        snapshots = try c.decodeIfPresent([BalanceSnapshot].self, forKey: .snapshots) ?? []
        transactions = try c.decodeIfPresent([LedgerTransaction].self, forKey: .transactions) ?? []
        orders = try c.decodeIfPresent([Order].self, forKey: .orders) ?? []
    }
}

/// Categories that move money between your own accounts. Never counted as spending.
public let transferCategories: Set<String> = ["TRANSFER_IN", "TRANSFER_OUT", "LOAN_PAYMENTS", "INCOME"]

public extension Decimal {
    func rounded(_ scale: Int = 2) -> Decimal {
        var value = self
        var result = Decimal()
        NSDecimalRound(&result, &value, scale, .bankers)
        return result
    }

    var doubleValue: Double { NSDecimalNumber(decimal: self).doubleValue }
}
