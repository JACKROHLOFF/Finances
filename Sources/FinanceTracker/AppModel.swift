import AppKit
import AuthenticationServices
import CryptoKit
import FinanceCore
import LocalAuthentication
import Observation
import SwiftUI

@Observable
final class AppModel {
    nonisolated enum Phase: Equatable { case launching, onboarding, locked, unlocked }

    nonisolated enum Section: String, CaseIterable, Identifiable, Hashable {
        case overview, activity, accounts
        var id: String { rawValue }
        var title: String {
            switch self {
            case .overview: "Overview"
            case .activity: "Activity"
            case .accounts: "Accounts"
            }
        }
        var symbol: String {
            switch self {
            case .overview: "chart.pie.fill"
            case .activity: "list.bullet.rectangle.portrait.fill"
            case .accounts: "building.columns.fill"
            }
        }
    }

    struct Toast: Identifiable, Equatable {
        enum Style { case info, success, error
            var symbol: String { switch self { case .info: "info.circle.fill"; case .success: "checkmark.circle.fill"; case .error: "exclamationmark.triangle.fill" } }
            var tint: Color { switch self { case .info: .blue; case .success: .green; case .error: .orange } }
        }
        var id = UUID()
        var message: String
        var style: Style
    }

    /// Where a drill-down from Overview should land in Activity.
    nonisolated struct ActivityFilter: Equatable {
        var accountID: UUID?
        var category: String?
        var since: Day?
        var isEmpty: Bool { accountID == nil && category == nil && since == nil }
    }

    // MARK: State

    var phase: Phase = .launching
    /// Empty while locked. Replaced (not mutated) on lock so nothing lingers in memory.
    var store = FinanceStore()
    var section: Section? = .overview
    var activityFilter = ActivityFilter()
    var isSyncing = false
    var isWorking = false
    var unlockFailures = 0
    /// The lock screen offers Touch ID automatically once, at launch — not after an idle auto-lock.
    @ObservationIgnored var hasAutoPrompted = false
    var toast: Toast?
    var showingImporter = false
    var showingManualAccount = false
    var isSyncingReceipts = false
    /// Name of the folder watched for Venmo/PayPal/Amazon exports (nil = off).
    var watchedFolderName: String?

    var autoLockMinutes: Int = UserDefaults.standard.object(forKey: "autoLockMinutes") as? Int ?? 15 {
        didSet { UserDefaults.standard.set(autoLockMinutes, forKey: "autoLockMinutes") }
    }
    var lockOnSleep: Bool = UserDefaults.standard.object(forKey: "lockOnSleep") as? Bool ?? true {
        didSet { UserDefaults.standard.set(lockOnSleep, forKey: "lockOnSleep") }
    }
    var showInMenuBar: Bool = UserDefaults.standard.object(forKey: "showInMenuBar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showInMenuBar, forKey: "showInMenuBar") }
    }

    @ObservationIgnored let vault = Vault()
    @ObservationIgnored private let writer = LedgerWriter()
    @ObservationIgnored private let webAuth = WebAuthPresenter()
    /// Grows with every snapshot handed to the vault, so a slow save can't overwrite a newer one.
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var lastActivity = Date()
    @ObservationIgnored private var observers: [Any] = []
    @ObservationIgnored private var started = false
    @ObservationIgnored private var watchedFolder: URL?

    static let syncInterval: TimeInterval = 6 * 3600

    // MARK: Lifecycle

    /// Debug-only sample-data mode (see DemoData.swift). Never touches the vault.
    @ObservationIgnored private(set) var isDemo = false

    func start() {
        guard !started else { return }
        started = true
        #if DEBUG
        if let mode = Demo.mode {
            isDemo = true
            hasAutoPrompted = true
            if let appearance = Demo.appearance { NSApp.appearance = appearance }
            switch mode {
            case "lock": phase = .locked
            case "onboarding": phase = .onboarding
            default:
                store = FinanceStore(ledger: Demo.ledger())
                section = Section(rawValue: mode) ?? .overview
                phase = .unlocked
            }
            NSApp.activate()
            Demo.snapshotIfRequested()
            return
        }
        #endif
        phase = vault.exists ? .locked : .onboarding
        resolveWatchedFolder()
        installObservers()
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                self?.tick()
            }
        }
    }

    private func installObservers() {
        if let monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel, .mouseMoved],
            handler: { [weak self] event in
                MainActor.assumeIsolated { self?.lastActivity = Date() }
                return event
            }
        ) { observers.append(monitor) }

        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.lockForSystemEvent() }
            })
        }
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.lockForSystemEvent() }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveNow() }
        })
    }

    private func tick() {
        guard phase == .unlocked else { return }
        if Date().timeIntervalSince(lastActivity) > Double(autoLockMinutes) * 60 {
            lock()
            return
        }
        let last = store.settings.lastSyncAt ?? .distantPast
        if Date().timeIntervalSince(last) > Self.syncInterval {
            Task { await syncAll(quiet: true) }
        } else if !isSyncing {
            scanWatchedFolder()
        }
    }

    private func lockForSystemEvent() {
        if lockOnSleep { lock() }
    }

    // MARK: Onboarding

    /// Creates the vault and returns the recovery code. Then confirms Touch ID works by unlocking once.
    func createVault() async -> String? {
        guard !isWorking else { return nil }
        isWorking = true
        defer { isWorking = false }
        let vault = self.vault
        var created = false
        do {
            let code = try await Task.detached(priority: .userInitiated) { try vault.create(label: Host.current().localizedName ?? "This Mac") }.value
            created = true
            vault.lock()
            let header = try vault.header()
            let dek = try await Vault.unwrapWithDevice(header: header, provider: vault.keyProvider, reason: "turn on Touch ID for Finances")
            store = FinanceStore(ledger: try vault.open(dek: dek))
            lastActivity = Date()
            return code
        } catch {
            // Start over cleanly, but only ever delete the empty vault made a moment ago.
            if created { try? FileManager.default.removeItem(at: vault.directory) }
            show(error)
            return nil
        }
    }

    func finishOnboarding() {
        withMotion { phase = .unlocked }
    }

    // MARK: Unlock / lock

    func unlockWithTouchID() async {
        guard !isWorking, phase == .locked else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let header = try vault.header()
            let dek = try await Vault.unwrapWithDevice(header: header, provider: vault.keyProvider, reason: "unlock your finances")
            didUnlock(try vault.open(dek: dek))
        } catch let e as LAError where [.userCancel, .appCancel, .systemCancel].contains(e.code) {
            // Cancelled — not a failure.
        } catch {
            unlockFailures += 1
            show(error)
        }
    }

    func unlock(recoveryCode: String) async -> Bool {
        guard !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        do {
            let recovery = try vault.header().recovery
            let kek = try await Task.detached(priority: .userInitiated) { try Vault.recoveryKEK(code: recoveryCode, recovery: recovery) }.value
            didUnlock(try vault.unlock(recoveryKEK: kek))
            if !vault.hasDeviceKeyOnThisMac() {
                flash("Unlocked with your recovery code. Turn on Touch ID for this Mac in Settings → Security.", .info)
            }
            return true
        } catch {
            unlockFailures += 1
            show(error)
            return false
        }
    }

    private func didUnlock(_ ledger: Ledger) {
        lastActivity = Date()
        withMotion {
            store = FinanceStore(ledger: ledger)
            phase = .unlocked
        }
        Task { await syncAll(quiet: true) }
    }

    func lock() {
        guard phase == .unlocked else { return }
        saveNow()
        vault.lock()
        withMotion {
            phase = .locked
            store = FinanceStore()
            activityFilter = ActivityFilter()
        }
    }

    // MARK: Persistence

    /// Call after any change. Saves are debounced, sealed off the main thread, and serialized.
    func didChange() {
        guard !isDemo else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard let self, !Task.isCancelled, self.phase == .unlocked else { return }
            let snapshot = self.store.ledger
            self.revision += 1
            do { try await self.writer.save(snapshot, revision: self.revision, to: self.vault) } catch { self.show(error) }
        }
    }

    func saveNow() {
        saveTask?.cancel()
        guard !isDemo, phase == .unlocked, vault.isUnlocked else { return }
        revision += 1
        do { try vault.save(store.ledger, revision: revision) } catch { show(error) }
    }

    func mutate(_ change: (FinanceStore) -> Void) {
        change(store)
        didChange()
    }

    // MARK: Plaid

    var plaidClient: PlaidClient? { PlaidClient(settings: store.settings) }

    /// Everything: watched folder, Plaid, then Gmail receipts (so orders can match fresh card charges).
    func syncAll(quiet: Bool = false) async {
        guard phase == .unlocked, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        scanWatchedFolder()
        let plaidOK = await syncPlaid(quiet: quiet)
        await syncReceipts(quiet: quiet)
        store.settings.lastSyncAt = Date()
        didChange()
        if plaidOK && !quiet { flash("Everything’s up to date.", .success) }
    }

    /// Returns false if any connection failed (already reported).
    private func syncPlaid(quiet: Bool) async -> Bool {
        guard let client = plaidClient else {
            if !quiet && !store.settings.gmailConnected { flash("Add your Plaid keys in Settings to sync banks and cards.", .info) }
            return true
        }
        let connections = store.ledger.connections.filter { $0.source == .plaid && $0.accessToken != nil }
        guard !connections.isEmpty else { return true }
        let realtime = store.settings.realtimeBalances
        var failed: [String] = []
        for c in connections {
            do {
                let fetched = try await client.fetch(connectionID: c.id, accessToken: c.accessToken!, cursor: c.syncCursor, realtimeBalances: realtime)
                guard phase == .unlocked else { return false }
                withMotion(Motion.settle) { store.apply(fetched) }
            } catch {
                guard phase == .unlocked else { return false }
                store.markFailed(c.id, error)
                failed.append(c.institutionName)
            }
        }
        store.reconcileWalletFunding()
        store.matchOrders()
        if !failed.isEmpty {
            flash("Couldn’t update \(failed.joined(separator: ", ")). See Accounts.", .error)
            return false
        }
        return true
    }

    /// Opens Plaid's Hosted Link in Apple's secure sign-in sheet. With `reconnect`, repairs a broken login.
    func linkWithPlaid(reconnect: Connection? = nil) async {
        guard let client = plaidClient else {
            flash("Add your Plaid client ID and secret in Settings first.", .info)
            openSettings()
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            let token: PlaidClient.LinkToken
            do {
                token = try await client.createHostedLink(accessToken: reconnect?.accessToken, completionRedirect: "financetracker://plaid-complete")
            } catch let e as PlaidError where e.errorType == "INVALID_REQUEST" || e.errorCode == "INVALID_FIELD" {
                // Some Plaid configurations reject custom-scheme redirects; Hosted Link still works without one.
                token = try await client.createHostedLink(accessToken: reconnect?.accessToken, completionRedirect: nil)
            }
            guard let link = token.hostedLinkUrl.flatMap(URL.init(string:)) else {
                throw AppError("Plaid didn’t return a Hosted Link URL. Make sure Hosted Link is enabled for your Plaid account.")
            }
            _ = await webAuth.present(link, callbackScheme: "financetracker")

            if let reconnect {
                store.updateConnection(reconnect.id) { $0.status = .ok; $0.statusDetail = nil }
                await syncAll()
                return
            }
            // Plaid records the result server-side; it can take a moment to appear.
            var items: [PlaidClient.LinkedItem] = []
            for attempt in 0..<6 {
                items = try await client.linkResults(linkToken: token.linkToken)
                if !items.isEmpty { break }
                try await Task.sleep(for: .milliseconds(attempt == 0 ? 300 : 900))
            }
            guard !items.isEmpty else { return } // closed without linking
            for item in items {
                let exchange = try await client.exchange(publicToken: item.publicToken)
                store.addPlaidItem(exchange, institutionName: item.institutionName, institutionID: item.institutionID)
            }
            didChange()
            flash("\(items.compactMap(\.institutionName).joined(separator: ", ")) connected.", .success)
            isWorking = false
            await syncAll(quiet: true)
        } catch {
            show(error)
        }
    }

    func addSandboxBank() async {
        guard let client = plaidClient, client.environment == .sandbox else { return }
        do {
            let exchange = try await client.exchange(publicToken: client.sandboxPublicToken())
            store.addPlaidItem(exchange, institutionName: "First Platypus Bank (sandbox)", institutionID: "ins_109508")
            didChange()
            await syncAll(quiet: true)
            flash("Sandbox bank added with test data.", .success)
        } catch {
            show(error)
        }
    }

    func remove(_ connection: Connection) async {
        if connection.source == .plaid, let token = connection.accessToken, let client = plaidClient {
            do {
                if let mismatch = client.environmentMismatch(accessToken: token) {
                    // Test banks can go without telling Plaid. A real one must be disconnected there too.
                    guard PlaidEnvironment(accessToken: token) == .sandbox else { throw mismatch }
                } else {
                    try await client.removeItem(accessToken: token)
                }
            } catch let e as PlaidError where e.errorCode == "ITEM_NOT_FOUND" {} catch {
                show(error)
                return
            }
        }
        withMotion { store.removeConnection(connection.id) }
        didChange()
    }

    // MARK: Gmail receipts

    /// Signs in to Google (read-only Gmail) using your own OAuth client, then reads receipts.
    func connectGmail(clientID raw: String) async {
        let client = GmailClient(clientID: raw)
        guard client.clientID.hasSuffix(".apps.googleusercontent.com") else {
            flash("That doesn’t look like a Google OAuth client ID (it ends in .apps.googleusercontent.com).", .error)
            return
        }
        let pkce = GmailClient.PKCE()
        guard let callback = await webAuth.present(client.authorizationURL(pkce), callbackScheme: client.redirectScheme) else { return }
        do {
            let tokens = try await client.exchange(callback: callback, pkce: pkce)
            guard let refresh = tokens.refreshToken else {
                throw AppError("Google didn’t grant offline access. Remove Finances at myaccount.google.com → Security → Third-party access, then connect again.")
            }
            let email = try? await client.emailAddress(accessToken: tokens.accessToken)
            mutate { store in
                store.settings.gmailClientID = client.clientID
                store.settings.gmailRefreshToken = refresh
                store.settings.gmailAccount = email
                store.settings.gmailLastSyncAt = nil
            }
            flash("Gmail connected. Reading receipts…", .success)
            await syncReceipts(quiet: false)
        } catch {
            show(error)
        }
    }

    func disconnectGmail() {
        mutate { store in
            store.settings.gmailRefreshToken = nil
            store.settings.gmailAccount = nil
            store.settings.gmailLastSyncAt = nil
        }
        flash("Gmail disconnected. To revoke access completely, remove it at myaccount.google.com → Security.", .info)
    }

    /// Reads new receipts since the last run (first run: the past 4 months).
    func syncReceipts(quiet: Bool = true) async {
        let settings = store.settings
        guard phase == .unlocked, !isSyncingReceipts, settings.gmailConnected,
              let clientID = settings.gmailClientID, let refreshToken = settings.gmailRefreshToken else { return }
        let senders = ReceiptSender.allCases.filter { settings.receiptsEnabled($0) }
        guard !senders.isEmpty else { return }
        isSyncingReceipts = true
        defer { isSyncingReceipts = false }
        let client = GmailClient(clientID: clientID)
        // Overlap the last window by two days; anything already seen merges or de-duplicates.
        let since = (settings.gmailLastSyncAt ?? Date().addingTimeInterval(-120 * 86_400)).addingTimeInterval(-2 * 86_400)
        do {
            let token = try await client.refresh(refreshToken)
            let ids = try await client.messageIDs(query: GmailClient.query(senders: senders, since: since), accessToken: token)
            var parsed: [ParsedEmail] = []
            for id in ids {
                let message = try await client.message(id, accessToken: token)
                if let p = ReceiptParser.parse(message) { parsed.append(p) }
                guard phase == .unlocked else { return }
            }
            let result = withMotion(Motion.settle) { store.applyReceipts(parsed) }
            store.settings.gmailLastSyncAt = Date()
            didChange()
            if !quiet || result.orders + result.payments > 0 {
                flash("Receipts: \(result.orders) order emails, \(result.payments) new payments, \(result.matched) matched to charges.", .success)
            }
        } catch GmailError.signedOut {
            store.settings.gmailRefreshToken = nil
            didChange()
            flash(GmailError.signedOut.errorDescription ?? "", .error)
        } catch {
            if !quiet { show(error) }
        }
    }

    // MARK: Watched folder

    private static let bookmarkKey = "watchedFolderBookmark"
    private static let seenKey = "watchedFolderSeen"

    /// Your real ~/Downloads (inside the sandbox, the home directory points at the container).
    private var realDownloads: URL {
        let home = getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home).appending(path: "Downloads", directoryHint: .isDirectory)
    }

    /// Asks once for permission to read a folder (Downloads by default); remembered across launches.
    func chooseWatchedFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = realDownloads
        panel.prompt = "Watch This Folder"
        panel.message = "Finances will import Venmo, PayPal, and Amazon exports that appear in this folder. Other files are ignored."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let bookmark = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.standard.set(bookmark, forKey: Self.bookmarkKey)
            resolveWatchedFolder()
            scanWatchedFolder(announceEmpty: true)
        } catch {
            show(error)
        }
    }

    func stopWatchingFolder() {
        watchedFolder?.stopAccessingSecurityScopedResource()
        watchedFolder = nil
        watchedFolderName = nil
        UserDefaults.standard.removeObject(forKey: Self.bookmarkKey)
    }

    private func resolveWatchedFolder() {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale),
              url.startAccessingSecurityScopedResource() else { return }
        if stale, let fresh = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(fresh, forKey: Self.bookmarkKey)
        }
        watchedFolder = url
        watchedFolderName = url.lastPathComponent
    }

    /// Imports supported CSVs that are new or changed in the watched folder (and one level of
    /// subfolders, where Safari unzips Amazon's export). Files from the last 60 days only.
    func scanWatchedFolder(announceEmpty: Bool = false) {
        guard phase == .unlocked, !isDemo, let folder = watchedFolder,
              let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey],
                                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return }
        let cutoff = Date().addingTimeInterval(-60 * 86_400)
        var seen = Set(UserDefaults.standard.stringArray(forKey: Self.seenKey) ?? [])
        var imported: [String] = []
        for case let url as URL in walker {
            if walker.level > 2 { walker.skipDescendants(); continue }
            guard url.pathExtension.lowercased() == "csv",
                  let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey]),
                  v.isRegularFile == true, let modified = v.contentModificationDate, modified > cutoff, (v.fileSize ?? 0) < 30_000_000
            else { continue }
            let key = SHA256.hash(data: Data("\(url.path)|\(modified.timeIntervalSince1970)".utf8)).map { String(format: "%02x", $0) }.joined()
            guard seen.insert(key).inserted else { continue }
            guard let data = try? Data(contentsOf: url),
                  let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
                  StatementImporter.detect(text) != nil || AmazonOrderImporter.looksLike(text) else { continue }
            if let result = try? withMotion(Motion.settle, { try store.importFile(text: text) }) {
                imported.append(result.summary)
            }
        }
        UserDefaults.standard.set(Array(seen.suffix(5_000)), forKey: Self.seenKey)
        if !imported.isEmpty {
            didChange()
            flash("Imported from \(folder.lastPathComponent): " + imported.joined(separator: "; ") + ".", .success)
        } else if announceEmpty {
            flash("Watching \(folder.lastPathComponent). New Venmo, PayPal, and Amazon exports will import automatically.", .info)
        }
    }

    // MARK: Imports

    func importFiles(_ urls: [URL]) {
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let text: String
                if let utf8 = try? String(contentsOf: url, encoding: .utf8) {
                    text = utf8
                } else {
                    text = try String(contentsOf: url, encoding: .isoLatin1)
                }
                let result = try withMotion(Motion.settle) { try store.importFile(text: text) }
                flash(result.summary + "." + (result.warnings.first.map { " \($0)" } ?? ""), result.warnings.isEmpty ? .success : .info)
            } catch {
                show(error)
            }
        }
        didChange()
    }

    func addManualAccount(name: String, kind: AccountKind, balance: Decimal) {
        mutate { store in
            let c = store.addConnection(Connection(source: .manual, institutionName: name))
            store.upsertAccount(connectionID: c.id, .init(externalID: "manual-\(c.id.uuidString)", name: name, kind: kind, currentBalance: balance, availableBalance: balance))
        }
    }

    // MARK: Security settings

    func turnOnTouchIDForThisMac() async {
        do {
            try await Task.detached { [vault] in try vault.enrollDevice(label: Host.current().localizedName ?? "This Mac") }.value
            flash("Touch ID is on for this Mac.", .success)
        } catch {
            show(error)
        }
    }

    func newRecoveryCode() async -> String? {
        do {
            return try await Task.detached { [vault] in try vault.rotateRecoveryCode() }.value
        } catch {
            show(error)
            return nil
        }
    }

    // MARK: Navigation

    func showActivity(_ filter: ActivityFilter) {
        withMotion {
            activityFilter = filter
            section = .activity
        }
    }

    /// Bumped to ask the UI to open the Settings window (SwiftUI's `openSettings` lives in the view environment).
    var settingsRequest = 0

    func openSettings() {
        settingsRequest += 1
    }

    // MARK: Toasts

    func flash(_ message: String, _ style: Toast.Style = .info) {
        toastTask?.cancel()
        withMotion(Motion.touch) { toast = Toast(message: message, style: style) }
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(style == .error ? 7 : 4.5))
            guard !Task.isCancelled else { return }
            withMotion { self?.toast = nil }
        }
    }

    func show(_ error: Error) {
        flash((error as? LocalizedError)?.errorDescription ?? error.localizedDescription, .error)
    }
}

struct AppError: LocalizedError {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Serializes encrypted writes off the main actor.
actor LedgerWriter {
    func save(_ ledger: Ledger, revision: Int, to vault: Vault) throws {
        try vault.save(ledger, revision: revision)
    }
}

/// Presents a web sign-in (Plaid Hosted Link, Google) in ASWebAuthenticationSession — Apple's secure,
/// sandboxed sign-in sheet, the same one apps use for "Sign in with…". Ephemeral: no cookies are kept.
final class WebAuthPresenter: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func present(_ url: URL, callbackScheme: String) async -> URL? {
        await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
            let session = ASWebAuthenticationSession(url: url, callback: .customScheme(callbackScheme)) { @Sendable callbackURL, _ in
                continuation.resume(returning: callbackURL)
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = true
            self.session = session
            if !session.start() { continuation.resume(returning: nil) }
        }
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated { NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor() }
    }
}
