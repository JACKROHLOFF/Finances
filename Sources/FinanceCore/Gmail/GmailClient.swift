import CryptoKit
import Security
import Foundation

/// Minimal read-only Gmail client (OAuth 2.0 + PKCE, scope gmail.readonly).
/// You create your own Google OAuth client, so no one else's app ever sees your mail; tokens are
/// kept inside the encrypted ledger and messages are parsed on this Mac.
public struct GmailClient: Sendable {
    public static let scope = "https://www.googleapis.com/auth/gmail.readonly"
    public var clientID: String
    var session: URLSession = .shared

    public init(clientID: String) {
        self.clientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: OAuth

    /// For an iOS-type Google OAuth client "1234-abc.apps.googleusercontent.com", Google redirects to
    /// the reversed ID "com.googleusercontent.apps.1234-abc:/oauth2redirect".
    public var redirectScheme: String {
        clientID.split(separator: ".").reversed().joined(separator: ".")
    }

    public var redirectURI: String { "\(redirectScheme):/oauth2redirect" }

    public struct PKCE: Sendable {
        public var verifier: String
        public var challenge: String
        public var state: String

        public init() {
            func random(_ n: Int) -> String {
                var bytes = [UInt8](repeating: 0, count: n)
                _ = SecRandomCopyBytes(kSecRandomDefault, n, &bytes)
                return Data(bytes).base64URL
            }
            verifier = random(48)
            challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
            state = random(16)
        }
    }

    public func authorizationURL(_ pkce: PKCE) -> URL {
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            .init(name: "client_id", value: clientID),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: Self.scope),
            .init(name: "code_challenge", value: pkce.challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: pkce.state),
            .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "consent"),
        ]
        return c.url!
    }

    public struct Tokens: Decodable, Sendable {
        public var accessToken: String
        public var refreshToken: String?
        public var expiresIn: Int?
    }

    /// Exchanges the code from the redirect for tokens.
    public func exchange(callback: URL, pkce: PKCE) async throws -> Tokens {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let error = items.first(where: { $0.name == "error" })?.value { throw GmailError.denied(error) }
        guard items.first(where: { $0.name == "state" })?.value == pkce.state,
              let code = items.first(where: { $0.name == "code" })?.value else { throw GmailError.badCallback }
        return try await token([
            "client_id": clientID, "code": code, "code_verifier": pkce.verifier,
            "redirect_uri": redirectURI, "grant_type": "authorization_code",
        ])
    }

    public func refresh(_ refreshToken: String) async throws -> String {
        try await token(["client_id": clientID, "refresh_token": refreshToken, "grant_type": "refresh_token"]).accessToken
    }

    private func token(_ form: [String: String]) async throws -> Tokens {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var c = URLComponents()
        c.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = Data((c.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let body = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            if (body["error"] as? String) == "invalid_grant" { throw GmailError.signedOut }
            throw GmailError.http(body["error_description"] as? String ?? body["error"] as? String ?? "token request failed")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Tokens.self, from: data)
    }

    // MARK: Mail

    func get<T: Decodable>(_ path: String, query: [URLQueryItem] = [], accessToken: String) async throws -> T {
        var c = URLComponents(string: "https://gmail.googleapis.com/gmail/v1/users/me/\(path)")!
        if !query.isEmpty { c.queryItems = query }
        var request = URLRequest(url: c.url!)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw GmailError.signedOut }
        guard status == 200 else { throw GmailError.http("Gmail returned HTTP \(status)") }
        return try JSONDecoder().decode(T.self, from: data)
    }

    public func emailAddress(accessToken: String) async throws -> String {
        struct Profile: Decodable { var emailAddress: String }
        let p: Profile = try await get("profile", accessToken: accessToken)
        return p.emailAddress
    }

    /// The Gmail search used for receipts: only these senders, never Promotions.
    public static func query(senders: [ReceiptSender], since: Date) -> String {
        let from = senders.map(\.domain).joined(separator: " OR ")
        let after = Int(since.timeIntervalSince1970)
        return "from:(\(from)) -category:promotions -category:social after:\(after)"
    }

    public func messageIDs(query: String, accessToken: String, limit: Int = 500) async throws -> [String] {
        struct Page: Decodable {
            struct Ref: Decodable { var id: String }
            var messages: [Ref]?
            var nextPageToken: String?
        }
        var ids: [String] = []
        var pageToken: String?
        repeat {
            var q: [URLQueryItem] = [.init(name: "q", value: query), .init(name: "maxResults", value: "100")]
            if let pageToken { q.append(.init(name: "pageToken", value: pageToken)) }
            let page: Page = try await get("messages", query: q, accessToken: accessToken)
            ids += (page.messages ?? []).map(\.id)
            pageToken = page.nextPageToken
        } while pageToken != nil && ids.count < limit
        return Array(ids.prefix(limit))
    }

    public func message(_ id: String, accessToken: String) async throws -> EmailMessage {
        let raw: GmailMessage = try await get("messages/\(id)", query: [.init(name: "format", value: "full")], accessToken: accessToken)
        return raw.decoded
    }
}

public enum GmailError: LocalizedError, Sendable {
    case denied(String), badCallback, signedOut, http(String)

    public var errorDescription: String? {
        switch self {
        case .denied(let why): "Google sign-in was cancelled (\(why))."
        case .badCallback: "Google sign-in didn’t complete. Try connecting again."
        case .signedOut: "Gmail access expired or was revoked. Reconnect Gmail in Settings → Auto Sync."
        case .http(let why): "Gmail: \(why)"
        }
    }
}

// MARK: - Gmail message format → EmailMessage

struct GmailMessage: Decodable {
    struct Header: Decodable { var name: String; var value: String }
    struct Body: Decodable { var data: String? }
    struct Part: Decodable {
        var mimeType: String?
        var headers: [Header]?
        var body: Body?
        var parts: [Part]?
    }
    var id: String
    var internalDate: String?
    var payload: Part

    var decoded: EmailMessage {
        let headers = payload.headers ?? []
        func header(_ name: String) -> String { headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value ?? "" }
        let date = internalDate.flatMap(Double.init).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
        return EmailMessage(id: id, from: header("From"), subject: header("Subject"), date: date, text: Self.text(of: payload))
    }

    /// Prefers text/plain; falls back to text/html with tags stripped.
    static func text(of part: Part) -> String {
        var plain: [String] = [], html: [String] = []
        func walk(_ p: Part) {
            let type = (p.mimeType ?? "").lowercased()
            if let data = p.body?.data, let s = Data(base64URL: data).flatMap({ String(data: $0, encoding: .utf8) }) {
                if type == "text/plain" { plain.append(s) } else if type == "text/html" { html.append(s) }
            }
            p.parts?.forEach(walk)
        }
        walk(part)
        return plain.isEmpty ? html.map(HTMLText.strip).joined(separator: "\n") : plain.joined(separator: "\n")
    }
}

public enum HTMLText {
    /// Crude but adequate for receipts: drop style/script, turn block tags into newlines, strip tags, decode entities.
    public static func strip(_ html: String) -> String {
        var s = html
        for pattern in [#"<(style|script|head)[^>]*>[\s\S]*?</\1>"#] {
            s = s.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(of: #"<(br|/p|/div|/tr|/li|/h\d|/td)[^>]*>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&#36;": "$", "&rsquo;": "’", "&ldquo;": "“", "&rdquo;": "”", "&bull;": "•"]
        for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
        s = s.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\n\s*\n+"#, with: "\n", options: .regularExpression)
        return s
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL s: String) {
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        b += String(repeating: "=", count: (4 - b.count % 4) % 4)
        self.init(base64Encoded: b)
    }
}

public extension FinanceStore {
    struct ReceiptSyncResult: Sendable {
        public var scanned = 0
        public var orders = 0
        public var payments = 0
        public var matched = 0
    }

    /// Applies parsed emails to the ledger and links orders to card charges.
    func applyReceipts(_ parsed: [ParsedEmail]) -> ReceiptSyncResult {
        var r = ReceiptSyncResult(scanned: parsed.count)
        for p in parsed {
            switch p {
            case .order(let o):
                upsertOrder(o)
                r.orders += 1
            case .wallet(let w):
                if addWalletPayment(w) { r.payments += 1 }
            }
        }
        r.matched = matchOrders() + reconcileWalletFunding()
        return r
    }
}
