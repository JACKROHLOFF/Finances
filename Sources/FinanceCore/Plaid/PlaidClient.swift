import Foundation

/// Minimal Plaid REST client (https://plaid.com/docs/api/). Besides Google (only if you connect Gmail
/// receipts), Plaid is the only network service the app talks to. Credentials and access tokens live only inside the encrypted ledger.
public struct PlaidClient: Sendable {
    public var clientID: String
    public var secret: String
    public var environment: PlaidEnvironment
    var session: URLSession = .shared

    public init(clientID: String, secret: String, environment: PlaidEnvironment) {
        self.clientID = clientID
        self.secret = secret
        self.environment = environment
    }

    public init?(settings: LedgerSettings) {
        guard settings.plaidConfigured, let id = settings.plaidClientID, let secret = settings.plaidSecret else { return nil }
        self.init(clientID: id, secret: secret, environment: settings.plaidEnvironment)
    }

    /// Nil if `accessToken` can be used with this client. Otherwise an error that says what to do: a
    /// connection made in Sandbox never works with Production keys, or the other way around.
    public func environmentMismatch(accessToken: String) -> PlaidError? {
        guard let made = PlaidEnvironment(accessToken: accessToken), made != environment else { return nil }
        let name = made.rawValue.capitalized
        let advice = made == .sandbox
            ? "It only holds test data, so you can remove it."
            : "Switch Settings → Plaid back to Production to use or remove it."
        return PlaidError(errorCode: "ENVIRONMENT_MISMATCH", errorType: "INVALID_INPUT",
                          errorMessage: "Access token belongs to \(made.rawValue)",
                          displayMessage: "This connection was made in Plaid’s \(name) environment. \(advice)")
    }

    var baseURL: URL {
        switch environment {
        case .sandbox: URL(string: "https://sandbox.plaid.com")!
        case .production: URL(string: "https://production.plaid.com")!
        }
    }

    func call<Response: Decodable>(_ path: String, _ body: [String: Any]) async throws -> Response {
        var request = URLRequest(url: baseURL.appending(path: path))
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("2020-09-14", forHTTPHeaderField: "Plaid-Version")
        var payload = body
        payload["client_id"] = clientID
        payload["secret"] = secret
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            guard var error = try? JSONDecoder().decode(PlaidError.self, from: data) else {
                throw PlaidError(errorCode: "HTTP_\(status)", errorType: "API_ERROR", errorMessage: "Plaid returned HTTP \(status)", displayMessage: nil)
            }
            if error.errorCode == "INVALID_API_KEYS" {
                // Sandbox and Production use different secrets; say which one this attempt used.
                let other = environment == .sandbox ? "Production" : "Sandbox"
                error.displayMessage = "Plaid rejected this client ID or secret for the \(environment.rawValue.capitalized) environment. "
                    + "Check that the environment in Settings → Plaid matches the secret you pasted (a \(other) secret won’t work here)."
            }
            throw error
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Response.self, from: data)
    }

    // MARK: Hosted Link

    public struct LinkToken: Decodable, Sendable {
        public var linkToken: String
        public var hostedLinkUrl: String?
    }

    /// Creates a Hosted Link session. Pass `accessToken` to re-authenticate an existing login (update mode).
    public func createHostedLink(accessToken: String? = nil, completionRedirect: String?) async throws -> LinkToken {
        var body: [String: Any] = [
            "client_name": "Finances",
            "user": ["client_user_id": "local-owner"],
            "country_codes": ["US"],
            "language": "en",
        ]
        var hosted: [String: Any] = [:]
        if let completionRedirect { hosted["completion_redirect_uri"] = completionRedirect }
        body["hosted_link"] = hosted
        if let accessToken {
            body["access_token"] = accessToken
        } else {
            body["products"] = ["transactions"]
            body["transactions"] = ["days_requested": 730]
        }
        return try await call("/link/token/create", body)
    }

    public struct LinkedItem: Sendable {
        public var publicToken: String
        public var institutionName: String?
        public var institutionID: String?
    }

    struct LinkTokenGet: Decodable {
        struct Session: Decodable {
            struct Results: Decodable {
                struct ItemAdd: Decodable {
                    struct Institution: Decodable { var name: String?; var institutionId: String? }
                    var publicToken: String
                    var institution: Institution?
                }
                var itemAddResults: [ItemAdd]?
            }
            var results: Results?
            var finishedAt: String?
        }
        var linkSessions: [Session]?
    }

    /// After Hosted Link finishes, Plaid reports the result here (no redirect parsing needed).
    public func linkResults(linkToken: String) async throws -> [LinkedItem] {
        let r: LinkTokenGet = try await call("/link/token/get", ["link_token": linkToken])
        return (r.linkSessions ?? []).flatMap { $0.results?.itemAddResults ?? [] }.map {
            LinkedItem(publicToken: $0.publicToken, institutionName: $0.institution?.name, institutionID: $0.institution?.institutionId)
        }
    }

    public struct Exchange: Decodable, Sendable {
        public var accessToken: String
        public var itemId: String
    }

    public func exchange(publicToken: String) async throws -> Exchange {
        try await call("/item/public_token/exchange", ["public_token": publicToken])
    }

    /// Sandbox only: an Item with fake data, without any UI.
    public func sandboxPublicToken() async throws -> String {
        struct R: Decodable { var publicToken: String }
        let r: R = try await call("/sandbox/public_token/create", [
            "institution_id": "ins_109508", // First Platypus Bank
            "initial_products": ["transactions"],
        ])
        return r.publicToken
    }

    public func removeItem(accessToken: String) async throws {
        struct R: Decodable {}
        let _: R = try await call("/item/remove", ["access_token": accessToken])
    }

    // MARK: Data

    public struct PlaidAccount: Decodable, Sendable {
        public struct Balances: Decodable, Sendable {
            public var current: Decimal?
            public var available: Decimal?
            public var limit: Decimal?
            public var isoCurrencyCode: String?
            public var unofficialCurrencyCode: String?
        }
        public var accountId: String
        public var name: String
        public var officialName: String?
        public var mask: String?
        public var type: String
        public var subtype: String?
        public var balances: Balances
    }

    public func accounts(accessToken: String, realtime: Bool) async throws -> [PlaidAccount] {
        struct R: Decodable { var accounts: [PlaidAccount] }
        // /accounts/get = cached balances (free). /accounts/balance/get = live (billed per call).
        let r: R = try await call(realtime ? "/accounts/balance/get" : "/accounts/get", ["access_token": accessToken])
        return r.accounts
    }

    public struct PlaidTransaction: Decodable, Sendable {
        public struct Category: Decodable, Sendable { public var primary: String; public var detailed: String? }
        public struct Counterparty: Decodable, Sendable { public var name: String? }
        public var transactionId: String
        public var accountId: String
        /// Plaid convention: positive = money OUT.
        public var amount: Decimal
        public var isoCurrencyCode: String?
        public var unofficialCurrencyCode: String?
        public var date: String
        public var authorizedDate: String?
        public var name: String
        public var merchantName: String?
        public var pending: Bool
        public var paymentChannel: String?
        public var personalFinanceCategory: Category?
        public var counterparties: [Counterparty]?
    }

    public struct SyncPage: Decodable, Sendable {
        public struct Removed: Decodable, Sendable { public var transactionId: String }
        public var added: [PlaidTransaction]
        public var modified: [PlaidTransaction]
        public var removed: [Removed]
        public var nextCursor: String
        public var hasMore: Bool
    }

    public func syncTransactions(accessToken: String, cursor: String?) async throws -> SyncPage {
        var body: [String: Any] = ["access_token": accessToken, "count": 500]
        if let cursor, !cursor.isEmpty { body["cursor"] = cursor }
        return try await call("/transactions/sync", body)
    }
}

public struct PlaidError: Error, Decodable, LocalizedError, Sendable {
    public var errorCode: String
    public var errorType: String
    public var errorMessage: String
    public var displayMessage: String?

    enum CodingKeys: String, CodingKey {
        case errorCode = "error_code", errorType = "error_type", errorMessage = "error_message", displayMessage = "display_message"
    }

    public var errorDescription: String? { displayMessage ?? errorMessage }

    public var needsReauth: Bool {
        ["ITEM_LOGIN_REQUIRED", "PENDING_EXPIRATION", "PENDING_DISCONNECT", "ACCESS_NOT_GRANTED"].contains(errorCode)
    }
}
