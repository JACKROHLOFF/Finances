import SwiftUI

/// One control, one action: touch to unlock. Recovery is one level deeper, revealed on request.
struct LockView: View {
    @Environment(AppModel.self) private var model
    @Namespace private var glass
    @State private var showRecovery = false
    @State private var code = ""
    @FocusState private var codeFocused: Bool

    var body: some View {
        VStack(spacing: 28) {
            GlassEffectContainer(spacing: 24) {
                VStack(spacing: 18) {
                    Button {
                        Task { await model.unlockWithTouchID() }
                    } label: {
                        Image(systemName: "touchid")
                            .font(.system(size: 54, weight: .light))
                            .symbolEffect(.pulse, isActive: model.isWorking)
                            .frame(width: 128, height: 128)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    // Interactive glass gives the native press response: it flexes and
                    // brightens under the pointer, then springs back.
                    .glassEffect(.regular.interactive(), in: .circle)
                    .glassEffectID("orb", in: glass)
                    .dampedShake(model.unlockFailures)
                    .accessibilityLabel("Unlock with Touch ID")
                    .keyboardShortcut(.defaultAction)

                    if showRecovery {
                        HStack(spacing: 10) {
                            SecureField("Recovery code", text: $code)
                                .textFieldStyle(.plain)
                                .font(.system(.body, design: .monospaced))
                                .focused($codeFocused)
                                .onSubmit(submitCode)
                                .frame(width: 300)
                            Button("Unlock", action: submitCode)
                                .buttonStyle(.glassProminent)
                                .disabled(code.count < 20 || model.isWorking)
                        }
                        .padding(.leading, 18)
                        .padding(.trailing, 6)
                        .padding(.vertical, 6)
                        .glassEffect(.regular, in: .capsule)
                        .glassEffectID("recovery", in: glass)
                        .dampedShake(model.unlockFailures)
                    }
                }
            }

            VStack(spacing: 6) {
                Text("Finances is locked").font(.title2.weight(.semibold))
                Text("Touch ID, your Apple Watch, or your Mac password unlocks it.")
                    .foregroundStyle(.secondary)
            }

            Button(showRecovery ? "Hide recovery code" : "Use recovery code instead") {
                withMotion {
                    showRecovery.toggle()
                    code = ""
                }
                codeFocused = showRecovery
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .font(.callout)
        }
        .padding(40)
        .task {
            // Prompt right away when the app opens — but not after an auto-lock while you're away.
            guard !model.hasAutoPrompted else { return }
            model.hasAutoPrompted = true
            try? await Task.sleep(for: .milliseconds(450))
            if model.phase == .locked { await model.unlockWithTouchID() }
        }
    }

    private func submitCode() {
        Task {
            if await model.unlock(recoveryCode: code) { code = "" }
        }
    }
}
