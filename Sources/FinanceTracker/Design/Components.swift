import FinanceCore
import SwiftUI

/// A currency amount that rolls digit-by-digit to new values.
struct RollingAmount: View {
    var value: Decimal
    var currency = "USD"
    var font: Font = .body
    var colorBySign = false

    var body: some View {
        Text(value.money(currency))
            .font(font)
            .monospacedDigit()
            .foregroundStyle(colorBySign && value > 0 ? AnyShapeStyle(.green) : AnyShapeStyle(.primary))
            .contentTransition(.numericText(value: value.doubleValue))
            .motion(Motion.settle, value: value)
    }
}

/// Round glyph in a tinted glass disc.
struct GlyphDisc: View {
    var symbol: String
    var tint: Color
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.14), in: Circle())
    }
}

/// A fill bar whose length springs into place (credit utilization, category share).
struct SpringBar: View {
    var fraction: Double
    var tint: Color
    var height: CGFloat = 6
    var delayIndex = 0
    @State private var shown = false

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(tint.gradient)
                    .frame(width: max(height, geo.size.width * (shown ? min(max(fraction, 0), 1) : 0)))
            }
        }
        .frame(height: height)
        .onAppear { withMotion(Motion.arrive(delayIndex)) { shown = true } }
        .motion(Motion.settle, value: fraction)
    }
}

struct TransactionRow: View {
    var transaction: LedgerTransaction
    var accountName: String?
    /// The other half of a Venmo/PayPal ↔ bank/card pair, so each side can say what the other one is.
    var pair: LedgerTransaction? = nil
    var pairAccountName: String? = nil

    var body: some View {
        let style = CategoryStyle.of(transaction.category)
        HStack(spacing: 12) {
            GlyphDisc(symbol: style.symbol, tint: style.color)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(transaction.title).lineLimit(1)
                    if transaction.pending {
                        Text("Pending").font(.caption2).foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                    }
                    if transaction.orderID != nil {
                        Image(systemName: "shippingbox.fill").font(.caption2).foregroundStyle(.secondary)
                            .help("Matched to a retailer order — select to see the items")
                    }
                    if transaction.matchedTransactionID != nil {
                        Image(systemName: "link").font(.caption2).foregroundStyle(.secondary)
                            .help("Paired with the matching Venmo/PayPal or bank/card transaction")
                    }
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            Text(transaction.amount.money(transaction.currency))
                .monospacedDigit()
                .foregroundStyle(transaction.amount > 0 ? .green : .primary)
                .strikethrough(transaction.excludeFromSpending && transaction.amount < 0, color: .secondary)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }

    private var subtitle: String {
        var parts: [String] = []
        if let accountName { parts.append(accountName) }
        if pair != nil, transaction.fundedExternally {
            // Venmo/PayPal side: say which bank/card actually paid.
            if let who = transaction.counterparty, who != transaction.title { parts.append(who) }
            parts.append("paid with " + (pairAccountName ?? "your bank/card"))
        } else if let pair {
            // Bank/card side: say which Venmo/PayPal payment this was.
            let service = pair.paymentChannel == "venmo" ? "Venmo" : "PayPal"
            let who = pair.counterparty ?? pair.title
            parts.append("\(service) → \(who)")
            if pair.description != who, !pair.description.isEmpty { parts.append(pair.description) }
        } else {
            if let who = transaction.counterparty, who != transaction.title { parts.append(who) }
            if let note = transaction.note { parts.append(note) }
        }
        if parts.isEmpty { parts.append(CategoryStyle.of(transaction.category).name) }
        return parts.joined(separator: " · ")
    }
}

/// Floating glass capsule that springs up from the bottom edge.
struct ToastView: View {
    var toast: AppModel.Toast

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.style.symbol).foregroundStyle(toast.style.tint)
            Text(toast.message).lineLimit(3)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .glassEffect(.regular.tint(toast.style.tint.opacity(0.12)), in: .capsule)
        .padding(.bottom, 22)
        .frame(maxWidth: 560)
    }
}

/// Section heading used across the app.
struct Heading: View {
    var title: String
    var trailing: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title3.weight(.semibold))
            Spacer()
            if let trailing { Text(trailing).font(.callout).foregroundStyle(.secondary) }
        }
    }
}
