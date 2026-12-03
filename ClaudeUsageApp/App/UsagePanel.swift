import SwiftUI
import Charts

private let panelWidth: CGFloat = 376

/// NSVisualEffectView bridge so the borderless panel gets a native menu
/// material background (blur + vibrancy) instead of the popover chrome.
struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .menu
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) { v.material = material }
}

/// Applies native Liquid Glass on macOS 26+ and falls back to vibrancy on older macOS.
private struct PanelGlassBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else {
            content
                .background {
                    VisualEffectView()
                        .overlay(Color(nsColor: .windowBackgroundColor).opacity(0.55))
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                )
        }
    }
}

/// Severity tint by remaining quota percentage (green / yellow / red).
func remainingTint(_ remaining: Double) -> Color {
    switch remaining {
    case ...10: return .red
    case ...40: return Color(red: 0.93, green: 0.68, blue: 0.15)
    default: return .green
    }
}

// MARK: - Provider identity (glyph + brand color)

struct ProviderStyle {
    let glyph: String
    let color: Color
    let name: String
}

func providerStyle(_ id: String) -> ProviderStyle {
    switch id {
    case "claude": return ProviderStyle(glyph: "✳", color: Color(red: 0.85, green: 0.47, blue: 0.34), name: "Claude")
    case "gemini": return ProviderStyle(glyph: "✦", color: Color(red: 0.29, green: 0.53, blue: 0.96), name: "Antigravity")
    default: return ProviderStyle(glyph: "●", color: .secondary, name: id.capitalized)
    }
}

/// Reset like "3h 4m" / "2d 5h" / "now".
private func panelReset(_ date: Date?) -> String {
    guard let date else { return "" }
    let s = date.timeIntervalSinceNow
    if s <= 0 { return "now" }
    let h = Int(s) / 3600, m = (Int(s) % 3600) / 60
    if h > 24 { return "\(h / 24)d \(h % 24)h" }
    if h > 0 { return "\(h)h \(m)m" }
    return "\(m)m"
}

// MARK: - Shared state between AppDelegate and the popover

final class PanelModel: ObservableObject {
    @Published var snapshot: Snapshot?
    @Published var history: UsageHistory?
    @Published var refreshing = false

    var onRefresh: () -> Void = {}
    var onAdd: (String) -> Void = { _ in }      // provider id
    var onRemove: (String) -> Void = { _ in }   // "provider:email"
    var onLayoutChange: () -> Void = {}
    var onQuit: () -> Void = {}
}

// MARK: - Panel

struct UsagePanelView: View {
    @ObservedObject var model: PanelModel
    @State private var expandedProviders: Set<String> = []

    private var accounts: [AccountUsage] { model.snapshot?.accounts ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if accounts.isEmpty {
                empty
            } else if accounts.count > 6 {
                // Only large account lists scroll; the panel otherwise sizes to
                // its content so nothing overflows (and no scrollbar flickers
                // in mid-expand).
                ScrollView { content }
                    .frame(maxHeight: 560)
                    .scrollIndicators(.hidden)
            } else {
                content
            }
            Divider()
            footer
        }
        .frame(width: panelWidth)
        .modifier(PanelGlassBackground())
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            providerSections
        }
        .padding(14)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text("AI Usage").font(.system(size: 13, weight: .semibold))
            Spacer()
            if model.refreshing {
                ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 16, height: 16)
            }
            Button(action: model.onRefresh) {
                Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Refresh now")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    /// Account rings grouped under a provider header, so many accounts read as
    /// per-provider clusters rather than a flat scatter. Headers are shown only
    /// when more than one provider is present.
    private var providerSections: some View {
        let groups = Providers.all
            .map { provider in (provider, accounts.filter { $0.provider == provider.id }) }
            .filter { !$0.1.isEmpty }
        return VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(groups.enumerated()), id: \.offset) { _, entry in
                let providerID = entry.0.id
                let threshold = providerID == "gemini" ? 4 : 3
                let hasExtra = entry.1.contains { acct in acct.metrics.contains { $0.priority >= threshold } }
                let isExpanded = expandedProviders.contains(providerID)
                VStack(alignment: .leading, spacing: 8) {
                    if groups.count > 1 || hasExtra {
                        providerHeader(providerID, showExpand: hasExtra, isExpanded: isExpanded)
                    }
                    ringGrid(for: entry.1, expanded: isExpanded)
                }
            }
        }
    }

    private func providerHeader(_ id: String, showExpand: Bool, isExpanded: Bool) -> some View {
        let style = providerStyle(id)
        return HStack(spacing: 5) {
            ProviderMark(provider: id, size: 12)
            Text(style.name.uppercased())
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).kerning(0.5)
            Spacer()
            if showExpand {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        if isExpanded {
                            expandedProviders.remove(id)
                        } else {
                            expandedProviders.insert(id)
                        }
                    }
                    model.onLayoutChange()
                } label: {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Color.primary.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .help(isExpanded ? "Collapse" : "Show more")
            }
        }
    }

    private func ringGrid(for group: [AccountUsage], expanded: Bool) -> some View {
        VStack(spacing: 8) {
            ForEach(Array(group.enumerated()), id: \.offset) { _, account in
                AccountCard(
                    account: account,
                    expanded: expanded,
                    onRemove: { model.onRemove(account.key) }
                )
            }
        }
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Text("✳").font(.system(size: 34))
            Text("No accounts yet").font(.system(size: 13, weight: .semibold))
            Text("Add one below to see usage limits.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 28)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(Array(Providers.all.enumerated()), id: \.offset) { _, provider in
                    Button("\(provider.displayName) — from \(provider.captureHint)") {
                        model.onAdd(provider.id)
                    }
                }
            } label: {
                Label("Add Account", systemImage: "plus.circle")
                    .font(.system(size: 12, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            Spacer()
            Button("Quit", action: model.onQuit)
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}

// MARK: - Ring cell

/// Split 5h reset into ("01:14", "In 4h10m").
private func formatFiveHourReset(_ date: Date?) -> (time: String, countdown: String?) {
    guard let date else { return ("–", nil) }
    let tf = DateFormatter()
    tf.dateFormat = "HH:mm"
    let timeStr = tf.string(from: date)
    let seconds = max(0, Int(date.timeIntervalSinceNow))
    if seconds == 0 { return (timeStr, "Resetting") }
    let hours = seconds / 3600
    let mins = (seconds % 3600) / 60
    let rel = hours > 0 ? "In \(hours)h\(String(format: "%02d", mins))m" : "In \(mins)m"
    return (timeStr, rel)
}

/// Split weekly reset into ("23:59 04/12", "In 4 days") (hours shown only when days == 0).
private func formatWeeklyReset(_ date: Date?) -> (time: String, countdown: String?) {
    guard let date else { return ("–", nil) }
    let df = DateFormatter()
    df.dateFormat = "HH:mm dd/MM"
    let dateStr = df.string(from: date)
    let seconds = max(0, Int(date.timeIntervalSinceNow))
    if seconds == 0 { return (dateStr, "Resetting") }
    let totalHours = seconds / 3600
    let days = totalHours / 24
    let mins = (seconds % 3600) / 60
    let rel: String
    if days >= 1 {
        rel = days == 1 ? "In 1 day" : "In \(days) days"
    } else if totalHours > 0 {
        rel = "In \(totalHours)h\(String(format: "%02d", mins))m"
    } else {
        rel = "In \(mins)m"
    }
    return (dateStr, rel)
}

struct AccountCard: View {
    let account: AccountUsage
    let expanded: Bool
    let onRemove: () -> Void

    private var visibleMetrics: [AccountUsage.Metric] {
        guard !expanded else { return account.metrics }
        let threshold = account.provider == "gemini" ? 4 : 3
        return account.metrics.filter { $0.priority < threshold }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                ProviderMark(provider: account.provider, size: 13)
                Text(account.email)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                Text(account.plan)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
            }

            if let error = account.error {
                Text(error)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if visibleMetrics.isEmpty {
                Text("No limits reported.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            } else {
                let columns = [
                    GridItem(.flexible(), spacing: 14),
                    GridItem(.flexible(), spacing: 14),
                ]
                LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                    ForEach(Array(visibleMetrics.enumerated()), id: \.offset) { _, metric in
                        let remaining = max(0, min(100, 100 - metric.percent))
                        let isFiveHour = metric.priority == 0 || metric.priority == 4
                            || metric.label == "Session" || metric.label == "Claude"
                            || metric.label.localizedCaseInsensitiveContains("5h")
                        quotaColumn(
                            title: metric.label,
                            fraction: remaining / 100,
                            percentValue: Int(remaining),
                            tint: remainingTint(remaining),
                            reset: isFiveHour
                                ? formatFiveHourReset(metric.resetsAt)
                                : formatWeeklyReset(metric.resetsAt),
                            dimmed: false
                        )
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
        )
        .contentShape(Rectangle())
        .contextMenu {
            Button("Remove Account", role: .destructive, action: onRemove)
        }
    }

    private func quotaColumn(title: String, fraction: Double, percentValue: Int?, tint: Color, reset: (time: String, countdown: String?), dimmed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if let percentValue {
                    Text("\(percentValue)%")
                        .font(.system(size: 14, weight: .bold).monospacedDigit())
                        .foregroundStyle(.primary)
                    Text("left")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                } else {
                    Text("–")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.tertiary)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    if !dimmed {
                        Capsule()
                            .fill(tint)
                            .frame(width: max(0, min(1, fraction)) * geo.size.width)
                    }
                }
            }
            .frame(height: 5)

            HStack(spacing: 4) {
                Image(systemName: "clock")
                    .font(.system(size: 8.5))
                Text(reset.time)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if let countdown = reset.countdown {
                    Spacer(minLength: 4)
                    Text(countdown)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
            .font(.system(size: 9.5).monospacedDigit())
            .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Expanded account detail

struct AccountDetailView: View {
    let account: AccountUsage
    let history: UsageHistory?
    let onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ProviderMark(provider: account.provider, size: 12)
                Text(account.email).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(account.plan)
                    .font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(.quaternary))
                Spacer()
                Button(action: onRemove) {
                    Image(systemName: "trash").font(.system(size: 10))
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove account")
            }
            if let error = account.error {
                Text(error).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if account.metrics.isEmpty {
                Text("No limits reported.").font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                ForEach(Array(account.metrics.enumerated()), id: \.offset) { _, metric in
                    VStack(alignment: .leading, spacing: 2) {
                        PanelMetricRow(metric: metric)
                        if let note = paceNote(metric) {
                            Text(note)
                                .font(.system(size: 10))
                                .foregroundStyle(metric.percent >= 85 ? Color.red : .orange)
                        }
                    }
                }
                sparkline
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.07)))
    }

    /// Warns only when the projection lands meaningfully (10m+) before reset.
    private func paceNote(_ metric: AccountUsage.Metric) -> String? {
        guard let history, let resetsAt = metric.resetsAt,
              let eta = UsageHistory.projectedExhaustion(
                  history.points(for: account.key, metricLabel: metric.label), now: Date()),
              eta < resetsAt.addingTimeInterval(-10 * 60) else { return nil }
        return "On pace to hit 100% ≈\(formatGap(resetsAt.timeIntervalSince(eta))) before reset"
    }

    /// Last 24h of the headline metric; window resets read as sawtooth drops.
    /// Hidden until an hour of samples exists — less reads as a bare line.
    @ViewBuilder private var sparkline: some View {
        let points = sparkPoints
        if let first = points.first, let last = points.last,
           last.t.timeIntervalSince(first.t) >= 3600,
           let headline = account.headlineMetric {
            let tint = remainingTint(max(0, 100 - headline.percent))
            VStack(alignment: .leading, spacing: 2) {
                Text("\(headline.label) · last 24h")
                    .font(.system(size: 10)).foregroundStyle(.tertiary)
                Chart {
                    RuleMark(y: .value("Limit", 100))
                        .foregroundStyle(.secondary.opacity(0.3))
                        .lineStyle(StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                    ForEach(points, id: \.t) { point in
                        AreaMark(x: .value("Time", point.t), y: .value("Usage", point.p))
                            .foregroundStyle(tint.opacity(0.12))
                        LineMark(x: .value("Time", point.t), y: .value("Usage", point.p))
                            .foregroundStyle(tint)
                    }
                }
                .chartYScale(domain: 0 ... 100)
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .frame(height: 40)
            }
            .padding(.top, 2)
        }
    }

    private var sparkPoints: [UsageHistory.Point] {
        guard let history, let headline = account.headlineMetric else { return [] }
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        return history.points(for: account.key, metricLabel: headline.label).filter { $0.t >= cutoff }
    }
}

struct PanelMetricRow: View {
    let metric: AccountUsage.Metric

    var body: some View {
        HStack(spacing: 8) {
            Text(metric.label)
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            ProgressView(value: min(metric.percent, 100), total: 100)
                .progressViewStyle(.linear).tint(remainingTint(max(0, 100 - metric.percent)))
                .controlSize(.small).frame(width: 60)
            Text("\(Int(metric.percent))%")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(metric.percent >= 85 ? Color.red : .primary)
                .frame(width: 34, alignment: .trailing)
            Text(panelReset(metric.resetsAt))
                .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 46, alignment: .trailing)
        }
    }
}
