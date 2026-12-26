import Foundation

/// A statement file parsed into one wallet account plus its transactions.
public struct ParsedStatement: Sendable {
    public var source: ConnectionSource
    public var institution: String
    public var accountExternalID: String
    public var accountName: String
    public var subtype: String
    /// Wallet balance at the end of the statement, if the file has it.
    public var balance: Decimal?
    public var balanceAsOf: Day?
    public var currency: String
    public var transactions: [ImportedTransaction]
    public var warnings: [String]
}

public struct ImportedTransaction: Sendable {
    public var externalID: String
    public var day: Day
    public var description: String
    public var merchantName: String?
    public var counterparty: String?
    public var amount: Decimal
    public var currency = "USD"
    public var category: String?
    public var categoryDetail: String?
    public var paymentChannel: String?
    public var pending = false
    public var note: String?
    public var fundedExternally = false

    public init(externalID: String, day: Day, description: String, merchantName: String? = nil,
                counterparty: String? = nil, amount: Decimal) {
        self.externalID = externalID
        self.day = day
        self.description = description
        self.merchantName = merchantName
        self.counterparty = counterparty
        self.amount = amount
    }
}

public enum StatementKind: String, Sendable { case venmo, paypal }

public enum ImportError: LocalizedError {
    case unrecognized
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .unrecognized: "This file isn’t a Venmo statement or PayPal activity CSV."
        case .invalid(let why): why
        }
    }
}

public enum StatementImporter {
    public static func detect(_ text: String) -> StatementKind? {
        if VenmoImporter.looksLike(text) { return .venmo }
        if PayPalImporter.looksLike(text) { return .paypal }
        return nil
    }

    public static func parse(_ text: String, as kind: StatementKind? = nil) throws -> ParsedStatement {
        switch kind ?? detect(text) {
        case .venmo: try VenmoImporter.parse(text)
        case .paypal: try PayPalImporter.parse(text)
        case nil: throw ImportError.unrecognized
        }
    }
}
