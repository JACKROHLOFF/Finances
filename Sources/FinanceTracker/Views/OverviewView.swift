import Charts
import FinanceCore
import SwiftUI

/// Progressive disclosure, top to bottom:
///   1. Glance — net worth and its trend.
///   2. Groups — Cash / Credit / Venmo & PayPal as glass pills; tap one and its accounts flow out of it.
///   3. Detail — tap an account or category to drill into its transactions.
struct OverviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.store
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                if store.ledger.accounts.isEmpty {
                    ConnectFirstAccount()
                        .frame(maxWidth: 480)
                        .padding(36)
                        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                } else {
                    AttentionBanner()
                    HeroSection()
                    BucketsSection()
                    MonthSection()
                    RecentSection()
                }
            }
            .frame(maxWidth: 980)
            .padding(.horizontal, 32)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Overview")
    }
}

// MARK: - Attention

private struct AttentionBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let broken = model.store.ledger.connections.filter { $0.status != .ok }
        if let first = broken.first {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(broken.count == 1 ? "\(first.institutionName) needs attention" : "\(broken.count) connections need attention")
                        .font(.headline)
                    if let detail = first.statusDetail { Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
                }
                Spacer()
                if first.status == .needsReauth {
                    Button("Reconnect") { Task { await model.linkWithPlaid(reconnect: first) } }
                        .buttonStyle(.glassProminent)
                        .tint(.orange)
                } else {
                    Button("Review") { withMotion { model.section = .accounts } }.buttonStyle(.glass)
                }
            }
            .padding(14)
            .glassEffect(.regular.tint(.orange.opacity(0.12)), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

// MARK: - Hero: net worth + scrubbable trend

private struct HeroSection: View {
    @Environment(AppModel.self) private var model
    @State private var range = HistoryRange.sixMonths
    @State private var scrubbed: FinanceStore.HistoryPoint?
    @State private var hovering = false

    enum HistoryRange: Int, CaseIterable, Identifiable {
        case month = 30, quarter = 90, sixMonths = 180, year = 365
        var id: Int { rawValue }
        var label: String {
            switch self { case .month: "1M"; case .quarter: "3M"; case .sixMonths: "6M"; case .year: "1Y" }
        }
        var phrase: String {
            switch self { case .month: "past month"; case .quarter: "past 3 months"; case .sixMonths: "past 6 months"; case .year: "past year" }
        }
    }

    var body: some View {
        let store = model.store
        let worth = store.netWorth
        let points = store.netWorthHistory(days: range.rawValue)
        let shown = scrubbed?.value ?? worth.total
        let change = (points.last?.value ?? 0) - (points.first?.value ?? 0)

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(scrubbed.map { $0.day.friendly } ?? "Net worth")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
                Spacer()
                RangePicker(range: $range)
                    .opacity(hovering || scrubbed != nil ? 1 : 0)
                    .motion(Motion.touch, value: hovering)
            }
            RollingAmount(value: shown, font: .system(size: 54, weight: .semibold, design: .rounded))
            if points.count > 1 && scrubbed == nil {
                Label {
                    Text("\(change >= 0 ? "+" : "−")\(abs(change.doubleValue).formatted(.currency(code: "USD"))) \(range.phrase)")
                } icon: {
                    Image(systemName: change >= 0 ? "arrow.up.right" : "arrow.down.right")
                }
                .font(.callout.weight(.medium))
                .foregroundStyle(change >= 0 ? .green : .orange)
                .transition(.opacity)
            } else if scrubbed == nil {
                Text("\(worth.assets.money()) in assets · \(worth.liabilities.money()) owed")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if points.count > 1 {
                NetWorthChart(points: points, selected: $scrubbed)
                    .frame(height: 140)
                    .padding(.top, 10)
            }
        }
        .onHover { hovering = $0 }
    }
}

/// Segmented control whose selection is a lens that slides between options on a spring.
private struct RangePicker: View {
    @Binding var range: HeroSection.HistoryRange
    @Namespace private var lens

    var body: some View {
        HStack(spacing: 2) {
            ForEach(HeroSection.HistoryRange.allCases) { r in
                Button {
                    withMotion(Motion.touch) { range = r }
                } label: {
                    Text(r.label)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background {
                            if range == r {
                                Capsule().fill(Color.accentColor.opacity(0.22))
                                    .matchedGeometryEffect(id: "lens", in: lens)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .glassEffect(.regular, in: .capsule)
    }
}

private struct NetWorthChart: View {
    var points: [FinanceStore.HistoryPoint]
    @Binding var selected: FinanceStore.HistoryPoint?
    @State private var rawSelection: Date?

    var body: some View {
        let values = points.map(\.value.doubleValue)
        let lo = values.min() ?? 0, hi = values.max() ?? 1
        let pad = max((hi - lo) * 0.12, 1)
        let floor = lo - pad

        Chart(points) { p in
            AreaMark(x: .value("Day", p.date), yStart: .value("Base", floor), yEnd: .value("Net worth", p.value.doubleValue))
                .foregroundStyle(LinearGradient(colors: [Color.accentColor.opacity(0.26), Color.accentColor.opacity(0)], startPoint: .top, endPoint: .bottom))
                .interpolationMethod(.monotone)
            LineMark(x: .value("Day", p.date), y: .value("Net worth", p.value.doubleValue))
                .foregroundStyle(Color.accentColor)
                .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                .interpolationMethod(.monotone)
            if let s = selected, s.day == p.day {
                RuleMark(x: .value("Day", s.date))
                    .foregroundStyle(Color.secondary.opacity(0.35))
                PointMark(x: .value("Day", s.date), y: .value("Net worth", s.value.doubleValue))
                    .symbolSize(80)
                    .foregroundStyle(Color.accentColor)
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: floor...(hi + pad))
        .chartXSelection(value: $rawSelection)
        .onChange(of: rawSelection) { _, date in
            withMotion(Motion.touch) { selected = date.flatMap(nearest) }
        }
        // A detent on the trackpad for each day you scrub across.
        .sensoryFeedback(.alignment, trigger: selected?.day)
    }

    private func nearest(_ date: Date) -> FinanceStore.HistoryPoint? {
        points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }
}

// MARK: - Buckets: glass pills that flow open

private struct BucketsSection: View {
    @Environment(AppModel.self) private var model
    @Namespace private var glass
    @State private var open: Bucket?

    var body: some View {
        let store = model.store
        let buckets = Bucket.allCases.filter { b in store.ledger.accounts.contains { Bucket.of($0) == b } }

        // The container's spacing is the distance at which glass shapes start to fuse. It's below the gaps
        // between pills (12) and between pills and panel (14), so at rest they're separate pieces. While the
        // panel grows from under its pill it passes through that distance, so it flows out of the pill
        // like liquid and then pulls free.
        GlassEffectContainer(spacing: 8) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    ForEach(buckets) { bucket in
                        pill(bucket, store: store)
                            .glassEffectID(bucket, in: glass)
                    }
                }
                if let open {
                    let index = Double(buckets.firstIndex(of: open) ?? 0)
                    BucketPanel(bucket: open)
                        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                        .glassEffectID("panel", in: glass)
                        .glassEffectTransition(.identity)
                        // Starts tucked under the pill (inside the fusion distance) and drops into place.
                        .transition(.scale(scale: 0.08, anchor: UnitPoint(x: (index + 0.5) / Double(buckets.count), y: 0))
                            .combined(with: .offset(y: -18))
                            .combined(with: .opacity))
                }
            }
        }
        #if DEBUG
        .task {
            guard let b = Demo.openBucket else { return }
            guard Demo.bucketDelay > 0 else { open = b; return }
            try? await Task.sleep(for: .seconds(Demo.bucketDelay))
            withMotion { open = b }
        }
        #endif
    }

    private func pill(_ bucket: Bucket, store: FinanceStore) -> some View {
        let total = store.ledger.accounts.filter { Bucket.of($0) == bucket && !$0.hidden }.reduce(Decimal(0)) { $0 + ($1.currentBalance ?? 0) }
        let isOpen = open == bucket
        return Button {
            withMotion { open = isOpen ? nil : bucket }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: bucket.symbol).foregroundStyle(bucket.tint)
                    Text(bucket.title).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isOpen ? 180 : 0))
                }
                .font(.callout)
                RollingAmount(value: total, font: .title2.weight(.semibold))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(isOpen ? bucket.tint.opacity(0.2) : nil).interactive(),
                     in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityHint(isOpen ? "Hides accounts" : "Shows accounts")
    }
}

private struct BucketPanel: View {
    @Environment(AppModel.self) private var model
    var bucket: Bucket

    var body: some View {
        let store = model.store
        let accounts = store.ledger.accounts.filter { Bucket.of($0) == bucket }.sorted { ($0.currentBalance ?? 0) > ($1.currentBalance ?? 0) }

        VStack(alignment: .leading, spacing: 4) {
            if let note = bucket.note {
                Text(note).font(.caption).foregroundStyle(.secondary).padding(.bottom, 6)
            }
            ForEach(Array(accounts.enumerated()), id: \.element.id) { index, account in
                AccountLine(account: account, institution: store.connection(account.connectionID)?.institutionName ?? "", index: index)
                if index < accounts.count - 1 { Divider().opacity(0.5) }
            }
        }
        .padding(18)
    }
}

private struct AccountLine: View {
    @Environment(AppModel.self) private var model
    var account: Account
    var institution: String
    var index: Int
    @State private var appeared = false

    var body: some View {
        Button {
            model.showActivity(.init(accountID: account.id))
        } label: {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.displayName).fontWeight(.medium)
                    Text("\(institution) · updated \(account.balanceAsOf.relative)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text((account.currentBalance ?? 0).money(account.currency)).monospacedDigit()
                    if account.kind == .credit, let limit = account.creditLimit, limit > 0 {
                        let owed = account.currentBalance ?? 0
                        SpringBar(fraction: (owed / limit).doubleValue, tint: (owed / limit) > 0.5 ? .orange : .green, height: 4, delayIndex: index)
                            .frame(width: 110)
                        Text("\((limit - owed).money()) available").font(.caption2).foregroundStyle(.secondary)
                    } else if let available = account.availableBalance, available != account.currentBalance {
                        Text("\(available.money()) available").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .opacity(account.hidden ? 0.45 : 1)
        }
        .buttonStyle(.plain)
        .hoverLift(scale: 1.008)
        // Rows arrive one after another, released from just above their resting place.
        .offset(y: appeared ? 0 : -8)
        .opacity(appeared ? 1 : 0)
        .onAppear { withMotion(Motion.arrive(index)) { appeared = true } }
    }
}

// MARK: - This month

private struct MonthSection: View {
    @Environment(AppModel.self) private var model
    @State private var monthsBack = 0
    @State private var showAll = false
    @State private var openCategory: String?

    var body: some View {
        let store = model.store
        let (start, end) = monthBounds(monthsBack)
        let categories = store.spendingByCategory(since: start, until: end)
        let spent = categories.reduce(Decimal(0)) { $0 + $1.total }
        let income = store.income(since: start, until: end)
        let largest = categories.first?.total ?? 1
        let visible = showAll ? categories : Array(categories.prefix(4))

        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(monthTitle(start)).font(.title3.weight(.semibold)).contentTransition(.opacity)
                HStack(spacing: 4) {
                    Button("Previous month", systemImage: "chevron.left") { withMotion { monthsBack += 1; openCategory = nil } }
                    Button("Next month", systemImage: "chevron.right") { withMotion { monthsBack -= 1; openCategory = nil } }
                        .disabled(monthsBack == 0)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .controlSize(.small)
                Spacer()
                VStack(alignment: .trailing, spacing: 0) {
                    RollingAmount(value: spent, font: .title3.weight(.semibold))
                    Text("spent · \(income.money()) earned").font(.caption).foregroundStyle(.secondary)
                }
            }

            if categories.isEmpty {
                Text("No spending recorded this month.").foregroundStyle(.secondary).padding(.vertical, 8)
            } else {
                VStack(spacing: 2) {
                    ForEach(Array(visible.enumerated()), id: \.element.id) { index, c in
                        CategoryLine(total: c, share: (c.total / largest).doubleValue, index: index,
                                     isOpen: openCategory == c.category,
                                     merchants: openCategory == c.category ? store.merchants(in: c.category, since: start, until: end) : []) {
                            withMotion { openCategory = openCategory == c.category ? nil : c.category }
                        } seeAll: {
                            model.showActivity(.init(category: c.category, since: start))
                        }
                    }
                }
                if categories.count > 4 {
                    Button(showAll ? "Show less" : "Show all \(categories.count) categories") {
                        withMotion { showAll.toggle() }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
                }
                Text("Transfers between your accounts and credit card payments aren’t counted.")
                    .font(.caption).foregroundStyle(.tertiary)
            }
        }
    }

    private func monthBounds(_ back: Int) -> (Day, Day) {
        let cal = Calendar.current
        let anchor = cal.date(byAdding: .month, value: -back, to: Date()) ?? Date()
        let start = Days.monthStart(of: Days.day(anchor))
        let nextStart = cal.date(byAdding: .month, value: 1, to: Days.date(start) ?? anchor) ?? anchor
        return (start, Days.adding(-1, to: Days.day(nextStart)))
    }

    private func monthTitle(_ start: Day) -> String {
        guard let d = Days.date(start) else { return start }
        return monthsBack == 0 ? "This month" : d.formatted(.dateTime.month(.wide).year())
    }
}

private struct CategoryLine: View {
    var total: FinanceStore.CategoryTotal
    var share: Double
    var index: Int
    var isOpen: Bool
    var merchants: [FinanceStore.MerchantTotal]
    var toggle: () -> Void
    var seeAll: () -> Void

    var body: some View {
        let style = CategoryStyle.of(total.category)
        VStack(alignment: .leading, spacing: 8) {
            Button(action: toggle) {
                HStack(spacing: 12) {
                    GlyphDisc(symbol: style.symbol, tint: style.color, size: 28)
                    Text(style.name).frame(width: 170, alignment: .leading).lineLimit(1)
                    SpringBar(fraction: share, tint: style.color, height: 7, delayIndex: index)
                    Text(total.total.money()).monospacedDigit().frame(width: 100, alignment: .trailing)
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(isOpen ? AnyShapeStyle(.quaternary.opacity(0.6)) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            if isOpen {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(merchants.prefix(6)) { m in
                        HStack {
                            Text(m.name).lineLimit(1)
                            Text("×\(m.count)").font(.caption).foregroundStyle(.tertiary)
                            Spacer()
                            Text(m.total.money()).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .font(.callout)
                    }
                    Button("See \(total.count) transactions", action: seeAll)
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .padding(.top, 4)
                }
                .padding(.leading, 48)
                .padding(.trailing, 8)
                .padding(.bottom, 8)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

// MARK: - Recent

private struct RecentSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.store
        let recent = store.transactions(.init(limit: 5))
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Latest").font(.title3.weight(.semibold))
                    Spacer()
                    Button("See all activity") { model.showActivity(.init()) }
                        .buttonStyle(.plain).foregroundStyle(.tint)
                }
                ForEach(recent) { t in
                    TransactionRow(transaction: t, accountName: store.account(t.accountID)?.name,
                                   pair: t.matchedTransactionID.flatMap(store.transaction),
                                   pairAccountName: t.matchedTransactionID.flatMap(store.transaction).flatMap { store.account($0.accountID)?.name })
                }
            }
        }
    }
}
