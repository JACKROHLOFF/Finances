import AppKit
import FinanceCore
import SwiftUI

/// One idea per step. The glass card morphs between steps instead of pages sliding past.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @Namespace private var glass
    @State private var step = Step.welcome
    @State private var recoveryCode: String?
    @State private var revealed = false
    @State private var saved = false

    enum Step: Int { case welcome, protect, recovery, connect }

    var body: some View {
        GlassEffectContainer(spacing: 20) {
            VStack(spacing: 0) {
                Group {
                    switch step {
                    case .welcome: welcome
                    case .protect: protect
                    case .recovery: recovery
                    case .connect: connect
                    }
                }
                .transition(.blurReplace)
                .frame(maxWidth: 460)
                .padding(40)
            }
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 34, style: .continuous))
            .glassEffectID("card", in: glass)
        }
        .padding(40)
    }

    private func go(_ next: Step) {
        withMotion { step = next }
    }

    // MARK: Steps

    private var welcome: some View {
        VStack(spacing: 22) {
            Image(systemName: "chart.pie.fill")
                .font(.system(size: 52))
                .foregroundStyle(.tint)
                .symbolEffect(.bounce, value: step)
            VStack(spacing: 8) {
                Text("All your money, on your Mac").font(.largeTitle.weight(.semibold)).multilineTextAlignment(.center)
                Text("Checking, savings, credit cards, Venmo, and PayPal in one place. Encrypted, and stored only on this Mac.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Button("Get Started") { go(.protect) }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
    }

    private var protect: some View {
        VStack(spacing: 22) {
            Image(systemName: "touchid")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(.tint)
                .symbolEffect(.pulse, isActive: model.isWorking)
            VStack(spacing: 8) {
                Text("Lock it with Touch ID").font(.title.weight(.semibold))
                Text("Your data is encrypted with a key held by this Mac’s Secure Enclave. Only your fingerprint, Apple Watch, or Mac password can use it.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Button("Turn On Touch ID") {
                Task {
                    if let code = await model.createVault() {
                        recoveryCode = code
                        go(.recovery)
                    }
                }
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(model.isWorking)
            .keyboardShortcut(.defaultAction)
        }
    }

    private var recovery: some View {
        VStack(spacing: 20) {
            Image(systemName: "key.horizontal.fill").font(.system(size: 44)).foregroundStyle(.orange)
            VStack(spacing: 8) {
                Text("Your recovery code").font(.title.weight(.semibold))
                Text("If this Mac is lost or replaced, this code is the only way back in. Store it in Apple Passwords or on paper. It’s shown once.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            ZStack {
                Text(recoveryCode ?? "")
                    .font(.system(.title3, design: .monospaced).weight(.medium))
                    .textSelection(.enabled)
                    .blur(radius: revealed ? 0 : 9)
                    .padding(.vertical, 14).padding(.horizontal, 18)
                    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                if !revealed {
                    Button("Reveal", systemImage: "eye") { withMotion { revealed = true } }
                        .buttonStyle(.glass)
                }
            }
            if revealed {
                HStack {
                    Button("Copy", systemImage: "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(recoveryCode ?? "", forType: .string)
                        model.flash("Copied. Paste it into Apple Passwords, then copy something else to clear it.", .info)
                    }
                    .buttonStyle(.glass)
                    Toggle("I saved it somewhere safe", isOn: $saved).toggleStyle(.checkbox)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            Button("Continue") {
                recoveryCode = nil
                go(.connect)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(!saved)
        }
    }

    private var connect: some View {
        ConnectFirstAccount { model.finishOnboarding() }
    }
}

/// Offered at the end of onboarding and as Overview's empty state.
struct ConnectFirstAccount: View {
    @Environment(AppModel.self) private var model
    var onDone: (() -> Void)?
    @State private var showPlaidKeys = false
    @State private var clientID = ""
    @State private var secret = ""
    @State private var environment: PlaidEnvironment = .sandbox

    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 8) {
                Text("Add your first account").font(.title.weight(.semibold))
                Text("Start with whatever’s handy. You can add the rest any time with the + button.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            VStack(spacing: 10) {
                choice("Banks & credit cards", detail: "Connect securely through Plaid", symbol: "building.columns.fill") {
                    if model.store.settings.plaidConfigured {
                        onDone?()
                        Task { await model.linkWithPlaid() }
                    } else {
                        withMotion { showPlaidKeys.toggle() }
                    }
                }
                if showPlaidKeys {
                    plaidKeys.transition(.blurReplace.combined(with: .move(edge: .top)))
                }
                choice("Venmo or PayPal statement", detail: "Import a CSV you downloaded", symbol: "doc.text.fill") {
                    onDone?()
                    model.showingImporter = true
                }
            }
            if let onDone {
                Button("Skip for now", action: onDone).buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
    }

    private var plaidKeys: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Paste your keys from dashboard.plaid.com → Developers → Keys. Start with Sandbox to try it with test data.")
                .font(.callout).foregroundStyle(.secondary)
            Picker("Environment", selection: $environment) {
                Text("Sandbox (test data)").tag(PlaidEnvironment.sandbox)
                Text("Production (real accounts)").tag(PlaidEnvironment.production)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            TextField("Client ID", text: $clientID).textFieldStyle(.roundedBorder)
            SecureField("Secret", text: $secret).textFieldStyle(.roundedBorder)
            HStack {
                Link("Get keys", destination: URL(string: "https://dashboard.plaid.com/developers/keys")!)
                Spacer()
                Button("Save & Connect") {
                    model.mutate { store in
                        store.settings.plaidClientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
                        store.settings.plaidSecret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
                        store.settings.plaidEnvironment = environment
                    }
                    onDone?()
                    Task {
                        if environment == .sandbox { await model.addSandboxBank() } else { await model.linkWithPlaid() }
                    }
                }
                .buttonStyle(.glassProminent)
                .disabled(clientID.isEmpty || secret.isEmpty)
            }
        }
        .padding(16)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func choice(_ title: String, detail: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                GlyphDisc(symbol: symbol, tint: .accentColor, size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .hoverLift()
    }
}
