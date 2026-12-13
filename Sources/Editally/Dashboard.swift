import AppKit
import Charts
import SwiftUI

// MARK: - Period and stats

enum DashboardPeriod: String, CaseIterable, Identifiable {
    case today, week, month, allTime
    var id: String { rawValue }

    var label: String {
        switch self {
        case .today: return "Today"
        case .week: return "This week"
        case .month: return "This month"
        case .allTime: return "All time"
        }
    }

    /// The size of one bar in the activity chart.
    var bucket: Calendar.Component {
        switch self {
        case .today: return .hour
        case .week, .month: return .day
        case .allTime: return .month
        }
    }
}

struct DashboardBucket: Identifiable {
    var id: Date { start }
    var start: Date
    var end: Date
    var seconds: TimeInterval
}

struct DashboardProject: Identifiable {
    var id: String { key }
    var key: String
    var name: String
    var editor: String
    var seconds: TimeInterval
}

struct DashboardStats {
    var total: TimeInterval = 0
    var projects: [DashboardProject] = []
    var buckets: [DashboardBucket] = []
    /// Busiest day (or hour, for Today).
    var peak: (start: Date, seconds: TimeInterval)?
    var daysWorked = 0
    var sessionCount = 0

    var dailyAverage: TimeInterval { daysWorked > 0 ? total / Double(daysWorked) : 0 }

    static func compute(_ period: DashboardPeriod, store: Store?, now: Date = Date()) -> DashboardStats {
        guard let store else { return DashboardStats() }
        let cal = Calendar.current
        let range: DateInterval
        switch period {
        case .today:
            range = cal.dateInterval(of: .day, for: now) ?? DateInterval(start: now, duration: 86_400)
        case .week:
            range = cal.dateInterval(of: .weekOfYear, for: now) ?? DateInterval(start: now, duration: 7 * 86_400)
        case .month:
            range = cal.dateInterval(of: .month, for: now) ?? DateInterval(start: now, duration: 30 * 86_400)
        case .allTime:
            guard let first = store.sessions(from: .distantPast, to: .distantFuture).first?.start,
                  let firstMonth = cal.dateInterval(of: .month, for: first),
                  let thisMonth = cal.dateInterval(of: .month, for: now) else { return DashboardStats() }
            range = DateInterval(start: firstMonth.start, end: thisMonth.end)
        }

        let sessions = store.sessions(from: range.start, to: range.end)
        var stats = DashboardStats()
        stats.sessionCount = sessions.count

        // Buckets for the activity chart.
        var buckets: [DashboardBucket] = []
        var cursor = range.start
        while cursor < range.end, let next = cal.date(byAdding: period.bucket, value: 1, to: cursor) {
            buckets.append(DashboardBucket(start: cursor, end: min(next, range.end), seconds: 0))
            cursor = next
        }

        var byProject: [String: DashboardProject] = [:]
        var byDay: [Date: TimeInterval] = [:]

        for s in sessions {
            let start = max(s.start, range.start), end = min(s.end, range.end)
            guard end > start else { continue }
            let secs = end.timeIntervalSince(start)
            stats.total += secs
            byProject[s.projectKey, default: DashboardProject(key: s.projectKey, name: s.projectName,
                                                              editor: s.editor, seconds: 0)].seconds += secs

            // Split across bars, and across days for the peak and the average.
            for i in buckets.indices where buckets[i].end > start && buckets[i].start < end {
                buckets[i].seconds += min(end, buckets[i].end).timeIntervalSince(max(start, buckets[i].start))
            }
            var dayStart = cal.startOfDay(for: start)
            while dayStart < end, let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) {
                byDay[dayStart, default: 0] += min(end, dayEnd).timeIntervalSince(max(start, dayStart))
                dayStart = dayEnd
            }
        }

        stats.buckets = buckets
        stats.projects = byProject.values.sorted { $0.seconds > $1.seconds }
        stats.daysWorked = byDay.values.filter { $0 >= 60 }.count
        if period == .today {
            if let top = buckets.max(by: { $0.seconds < $1.seconds }), top.seconds > 0 { stats.peak = (top.start, top.seconds) }
        } else if let top = byDay.max(by: { $0.value < $1.value }), top.value > 0 {
            stats.peak = (top.key, top.value)
        }
        return stats
    }
}

// MARK: - Colours

/// Categorical colours for the projects chart, from the validated reference palette,
/// with separate steps for light and dark mode. Assigned in this fixed order to the
/// period's top five projects; the rest share a neutral "Other".
enum DashboardPalette {
    static let series: [Color] = [
        dynamic(light: 0x2a78d6, dark: 0x3987e5),   // blue
        dynamic(light: 0xeb6834, dark: 0xd95926),   // orange
        dynamic(light: 0x1baf7a, dark: 0x199e70),   // aqua
        dynamic(light: 0xeda100, dark: 0xc98500),   // yellow
        dynamic(light: 0xe87ba4, dark: 0xd55181),   // magenta
    ]
    static let other = dynamic(light: 0xb4b3ad, dark: 0x5f5e5a)
    static let bar = series[0]
    /// The lighter top of the activity bars' gradient.
    static let barTop = dynamic(light: 0x5b9cf0, dark: 0x6fadf7)

    /// Card surfaces: white on the light window, near-black widgets in dark mode.
    static let card = dynamic(light: 0xffffff, dark: 0x1c1c1e)

    static func color(forRank rank: Int) -> Color { rank < series.count ? series[rank] : other }

    static func dynamic(light: Int, dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                           blue: CGFloat(hex & 0xff) / 255, alpha: 1)
        })
    }
}

// MARK: - Dashboard view
//
// Liquid Glass keeps glass for the control layer: the period switcher at the top is a
// standard segmented control, which macOS 26 renders in glass on its own. The content
// below sits on solid, widget-like cards, so glass is never stacked on glass.

struct DashboardUI {
    var period: DashboardPeriod = .week
    var stats = DashboardStats()
    var hoveredBucket: Date?
}

struct DashboardView: View {
    @EnvironmentObject var tracker: Tracker
    private var ui = State(initialValue: DashboardUI())
    private var s: DashboardUI { ui.wrappedValue }

    var body: some View {
        VStack(spacing: 16) {
            Picker("Period", selection: ui.projectedValue.period) {
                ForEach(DashboardPeriod.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.large)
            .frame(maxWidth: 420)

            ScrollView {
                VStack(spacing: 12) {
                    statRow
                    HStack(alignment: .top, spacing: 12) {
                        projectsCard.frame(width: 260)
                        activityCard
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(4)   // room for the cards' shadows
                .padding(.bottom, 4)
            }
        }
        .padding(.top, 4)
        .onAppear(perform: reload)
        .onChange(of: s.period) { _ in
            ui.wrappedValue.hoveredBucket = nil
            withAnimation(.easeInOut(duration: 0.3)) { reload() }
        }
        .onChange(of: tracker.dataVersion) { _ in reload() }
        .onReceive(tracker.$todayTotals) { _ in reload() }   // live while tracking
    }

    private func reload() { ui.wrappedValue.stats = DashboardStats.compute(s.period, store: tracker.store) }

    // MARK: Stats

    private var statRow: some View {
        HStack(spacing: 12) {
            card(glow: DashboardPalette.series[0]) {
                VStack(alignment: .leading, spacing: 6) {
                    CardLabel(title: "Total \(s.period.label.lowercased())", symbol: "clock.fill",
                              tint: DashboardPalette.series[0])
                    DurationText(text: formatDuration(s.stats.total), size: 36)
                }
            }
            card {
                stat(title: s.period == .today ? "Peak hour" : "Peak day", symbol: "flame.fill",
                     tint: DashboardPalette.series[1], value: peakValue, detail: peakDetail)
            }
            if s.period == .today {
                card {
                    stat(title: "Sessions", symbol: "square.stack.fill", tint: DashboardPalette.series[2],
                         value: "\(s.stats.sessionCount)",
                         detail: s.stats.sessionCount == 1 ? "session" : "sessions")
                }
            } else {
                card {
                    stat(title: "Daily avg", symbol: "chart.line.uptrend.xyaxis", tint: DashboardPalette.series[2],
                         value: s.stats.daysWorked > 0 ? formatDuration(s.stats.dailyAverage) : "–",
                         detail: "across \(s.stats.daysWorked) day\(s.stats.daysWorked == 1 ? "" : "s") worked")
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var peakValue: String { s.stats.peak.map { formatDuration($0.seconds) } ?? "–" }

    private var peakDetail: String {
        guard let peak = s.stats.peak else { return "Nothing tracked yet" }
        switch s.period {
        case .today: return peak.start.formatted(.dateTime.hour())
        case .week: return peak.start.formatted(.dateTime.weekday(.wide))
        case .month, .allTime: return peak.start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        }
    }

    private func stat(title: String, symbol: String, tint: Color, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            CardLabel(title: title, symbol: symbol, tint: tint)
            DurationText(text: value, size: 24)
            Text(detail).font(.caption).foregroundColor(.secondary).lineLimit(1)
        }
    }

    // MARK: Projects

    private var projectsCard: some View {
        card {
            VStack(alignment: .leading, spacing: 16) {
                CardLabel(title: "Projects", symbol: "chart.pie.fill", tint: DashboardPalette.series[3])
                if s.stats.projects.isEmpty {
                    emptyText
                } else {
                    ZStack {
                        DonutChart(slices: donutSlices)
                        VStack(spacing: 1) {
                            DurationText(text: formatDuration(s.stats.total), size: 19)
                            Text("\(s.stats.projects.count) project\(s.stats.projects.count == 1 ? "" : "s")")
                                .font(.caption2).foregroundColor(.secondary)
                        }
                    }
                    .frame(width: 132, height: 132)
                    .frame(maxWidth: .infinity)

                    VStack(spacing: 10) {
                        ForEach(Array(s.stats.projects.enumerated()), id: \.element.id) { rank, p in
                            projectRow(p, color: DashboardPalette.color(forRank: rank))
                        }
                    }
                }
            }
        }
    }

    private func projectRow(_ p: DashboardProject, color: Color) -> some View {
        HStack(spacing: 9) {
            Capsule().fill(color).frame(width: 4, height: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(p.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(Editor.shortName(for: p.editor)).font(.caption2).foregroundColor(.secondary)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 2) {
                Text(formatDuration(p.seconds)).font(.callout.weight(.medium)).monospacedDigit()
                Text(percent(p.seconds))
                    .font(.system(size: 9.5, weight: .semibold)).monospacedDigit()
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(color.opacity(0.16)))
            }
        }
    }

    private var donutSlices: [DonutChart.Slice] {
        let top = s.stats.projects.prefix(DashboardPalette.series.count)
        var slices = top.enumerated().map { DonutChart.Slice(value: $0.element.seconds, color: DashboardPalette.color(forRank: $0.offset)) }
        let rest = s.stats.projects.dropFirst(DashboardPalette.series.count).reduce(0) { $0 + $1.seconds }
        if rest > 0 { slices.append(DonutChart.Slice(value: rest, color: DashboardPalette.other)) }
        return slices
    }

    private func percent(_ seconds: TimeInterval) -> String {
        guard s.stats.total > 0 else { return "" }
        let p = seconds / s.stats.total * 100
        return p < 1 ? "<1%" : "\(Int(p.rounded()))%"
    }

    // MARK: Activity

    private var activityCard: some View {
        card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center) {
                    CardLabel(title: "Activity", symbol: "chart.bar.fill", tint: DashboardPalette.series[0])
                    Spacer()
                    Text(hoverLabel)
                        .font(.system(size: 11, weight: .medium)).monospacedDigit()
                        .foregroundColor(s.hoveredBucket == nil ? .secondary : .primary)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                }
                if s.stats.total == 0 {
                    emptyText.frame(maxWidth: .infinity, minHeight: 200, alignment: .topLeading)
                } else {
                    activityChart.frame(minHeight: 220)
                }
            }
        }
    }

    private var hoveredBucket: DashboardBucket? {
        guard let start = s.hoveredBucket else { return nil }
        return s.stats.buckets.first { $0.start == start }
    }

    private var hoverLabel: String {
        guard let b = hoveredBucket else { return byLabel }
        return "\(bucketName(b.start)) · \(formatDuration(b.seconds))"
    }

    private var byLabel: String {
        switch s.period.bucket {
        case .hour: return "By hour"
        case .month: return "By month"
        default: return "By day"
        }
    }

    private func bucketName(_ date: Date) -> String {
        switch s.period {
        case .today: return date.formatted(.dateTime.hour())
        case .week: return date.formatted(.dateTime.weekday(.wide))
        case .month: return date.formatted(.dateTime.weekday(.abbreviated).day())
        case .allTime: return date.formatted(.dateTime.month(.wide).year())
        }
    }

    private var barFill: LinearGradient {
        LinearGradient(colors: [DashboardPalette.barTop, DashboardPalette.bar], startPoint: .top, endPoint: .bottom)
    }

    private var activityChart: some View {
        let unit = s.period.bucket
        let peakHours = (s.stats.buckets.map(\.seconds).max() ?? 0) / 3600
        let track = Color.primary.opacity(0.055)
        let fill = barFill
        let hovered = s.hoveredBucket
        return Chart(s.stats.buckets) { b in
            // A faint full-height track behind every bar, so empty hours and days still read.
            BarMark(x: .value("Time", b.start, unit: unit), y: .value("Hours", peakHours), stacking: .unstacked)
                .foregroundStyle(track)
                .cornerRadius(4)
            BarMark(x: .value("Time", b.start, unit: unit), y: .value("Hours", b.seconds / 3600), stacking: .unstacked)
                .foregroundStyle(fill)
                .cornerRadius(4)
                .opacity(hovered == nil || hovered == b.start ? 1 : 0.35)
        }
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3])).foregroundStyle(Color.secondary.opacity(0.3))
                AxisValueLabel {
                    if let h = value.as(Double.self) {
                        Text(h == 0 ? "0" : "\(h.formatted(.number.precision(.fractionLength(0...1))))h")
                            .font(.caption2).foregroundColor(.secondary)
                    }
                }
            }
        }
        .chartXAxis { xAxis }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let point):
                            let x = point.x - geo[proxy.plotAreaFrame].origin.x
                            if let date: Date = proxy.value(atX: x) {
                                ui.wrappedValue.hoveredBucket = s.stats.buckets.first { $0.start <= date && date < $0.end }?.start
                            }
                        case .ended:
                            ui.wrappedValue.hoveredBucket = nil
                        }
                    }
            }
        }
    }

    private var xAxis: some AxisContent {
        let format: Date.FormatStyle
        let stride: Calendar.Component
        let count: Int
        switch s.period {
        case .today: format = .dateTime.hour(); stride = .hour; count = 6
        case .week: format = .dateTime.weekday(.abbreviated); stride = .day; count = 1
        case .month: format = .dateTime.day(); stride = .day; count = 7
        case .allTime: format = .dateTime.month(.abbreviated); stride = .month; count = max(1, s.stats.buckets.count / 8)
        }
        return AxisMarks(values: .stride(by: stride, count: count)) { _ in
            AxisValueLabel(format: format, centered: true)
        }
    }

    // MARK: Pieces

    private var emptyText: some View {
        Text("Nothing tracked \(s.period == .allTime ? "yet" : s.period.label.lowercased())")
            .font(.callout).foregroundColor(.secondary)
    }

    private func card<Content: View>(glow: Color? = nil, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(16)
            .background(CardBackground(glow: glow))
    }
}

// MARK: - Card pieces

/// A widget-style card: solid surface, a hairline edge that catches the light at the top,
/// a soft shadow, and an optional accent glow from the top corner.
struct CardBackground: View {
    var glow: Color?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let dark = scheme == .dark
        let edge = dark ? [Color.white.opacity(0.13), Color.white.opacity(0.03)]
                        : [Color.black.opacity(0.08), Color.black.opacity(0.05)]
        return shape
            .fill(DashboardPalette.card)
            .overlay {
                if let glow {
                    shape.fill(RadialGradient(colors: [glow.opacity(dark ? 0.28 : 0.12), .clear],
                                              center: .topLeading, startRadius: 0, endRadius: 240))
                }
            }
            .overlay(shape.strokeBorder(LinearGradient(colors: edge, startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .shadow(color: .black.opacity(dark ? 0.35 : 0.07), radius: dark ? 10 : 8, x: 0, y: 3)
    }
}

/// Small-caps card title with a tinted symbol, like a widget header.
struct CardLabel: View {
    var title: String
    var symbol: String
    var tint: Color

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(tint)
            Text(title.uppercased())
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.7)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
    }
}

/// A duration such as "2h 05m", with the numbers large and the units small and grey.
struct DurationText: View {
    var text: String
    var size: CGFloat

    var body: some View {
        Self.styled(text, size: size)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .modifier(NumericTransition())
    }

    static func styled(_ string: String, size: CGFloat) -> Text {
        func piece(_ run: String, unit: Bool) -> Text {
            unit
                ? Text(verbatim: run).font(.system(size: (size * 0.5).rounded(), weight: .semibold, design: .rounded))
                    .foregroundColor(.secondary)
                : Text(verbatim: run).font(.system(size: size, weight: .semibold, design: .rounded)).monospacedDigit()
        }
        var result = Text(verbatim: "")
        var run = ""
        var runIsUnit = false
        for ch in string {
            let isUnit = ch.isLetter || ch == " "
            if !run.isEmpty && isUnit != runIsUnit {
                result = result + piece(run, unit: runIsUnit)
                run = ""
            }
            run.append(ch)
            runIsUnit = isUnit
        }
        if !run.isEmpty { result = result + piece(run, unit: runIsUnit) }
        return result
    }
}

/// Rolls digits when a number changes, where the system supports it (macOS 14+).
private struct NumericTransition: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 14, *) {
            content.contentTransition(.numericText())
        } else {
            content
        }
    }
}

// MARK: - Donut

/// A ring with rounded ends on each slice and a faint track behind it.
struct DonutChart: View {
    struct Slice {
        var value: Double
        var color: Color
    }

    let slices: [Slice]
    var lineWidth: CGFloat = 14

    var body: some View {
        GeometryReader { geo in
            let total = slices.reduce(0) { $0 + $1.value }
            let radius = max(1, (min(geo.size.width, geo.size.height) - lineWidth) / 2)
            // Room for the round caps plus a 2pt gap, as a fraction of the circumference.
            let gap = slices.count > 1 ? Double((lineWidth / 2 + 1) / (2 * .pi * radius)) : 0
            ZStack {
                Circle().stroke(Color.primary.opacity(0.06), lineWidth: lineWidth)
                ForEach(Array(segments(total: total).enumerated()), id: \.offset) { i, seg in
                    let range = trimmed(seg, gap: gap)
                    Circle()
                        .trim(from: range.from, to: range.to)
                        .stroke(slices[i].color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
            }
            .padding(lineWidth / 2)
        }
    }

    /// Shrinks a slice to leave a gap; a slice too thin for that shows as a dot.
    private func trimmed(_ seg: (from: Double, to: Double), gap: Double) -> (from: Double, to: Double) {
        let from = seg.from + gap, to = seg.to - gap
        if to > from { return (from, to) }
        let mid = (seg.from + seg.to) / 2
        return (mid, mid + 0.0001)
    }

    private func segments(total: Double) -> [(from: Double, to: Double)] {
        guard total > 0 else { return [] }
        var start = 0.0
        return slices.map { slice in
            let end = start + slice.value / total
            defer { start = end }
            return (start, end)
        }
    }
}
