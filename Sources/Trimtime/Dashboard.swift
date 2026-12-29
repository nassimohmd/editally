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
        case .week: return "This Week"
        case .month: return "This Month"
        case .allTime: return "All Time"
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
    var range = DateInterval()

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
        stats.range = range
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
            // Time added by hand has no hour, so it stays out of the hourly chart.
            for i in buckets.indices where !(period == .today && s.isAdded) && buckets[i].end > start && buckets[i].start < end {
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

extension DashboardPeriod {
    /// The period that contains `date`. All Time runs from the first session to now.
    func interval(containing date: Date, store: Store?) -> DateInterval {
        let cal = Calendar.current
        switch self {
        case .today: return cal.dateInterval(of: .day, for: date) ?? DateInterval(start: date, duration: 86_400)
        case .week: return cal.dateInterval(of: .weekOfYear, for: date) ?? DateInterval(start: date, duration: 7 * 86_400)
        case .month: return cal.dateInterval(of: .month, for: date) ?? DateInterval(start: date, duration: 30 * 86_400)
        case .allTime:
            let first = store?.sessions(from: .distantPast, to: .distantFuture).first?.start ?? Date()
            return DateInterval(start: cal.startOfDay(for: first), end: max(Date(), first).addingTimeInterval(86_400))
        }
    }

    /// "today", "this week", "this month", "all time".
    var phrase: String { self == .allTime ? "all time" : label.lowercased() }
}

// MARK: - Dashboard

struct DashboardUI {
    var stats = DashboardStats()
    var hovered: Date?
}

struct DashboardView: View {
    @EnvironmentObject var tracker: Tracker
    @EnvironmentObject var nav: Navigation
    private var ui = State(initialValue: DashboardUI())
    private var s: DashboardUI { ui.wrappedValue }
    private var period: DashboardPeriod { nav.period }

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 18) {
                totalCard
                peakCard
                sessionsCard
            }
            .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .top, spacing: 18) {
                projectsCard.frame(width: 340)
                activityCard
            }
            .frame(minHeight: 300, maxHeight: .infinity)
        }
        .padding(.horizontal, 28)
        .padding(.top, 10)
        .padding(.bottom, 28)
        .onAppear(perform: reload)
        .onChange(of: nav.period) { _ in
            ui.wrappedValue.hovered = nil
            withAnimation(.easeInOut(duration: 0.25)) { reload() }
        }
        .onChange(of: tracker.dataVersion) { _ in reload() }
        .onReceive(tracker.$todayTotals) { _ in reload() }   // live while tracking
    }

    private func reload() { ui.wrappedValue.stats = DashboardStats.compute(period, store: tracker.store) }

    // MARK: Stat cards

    private var totalCard: some View {
        let goal = tracker.dailyGoalHours * 3600
        var label = "Total \(period.phrase)"
        if period == .today, goal > 0 {
            label += " · \(Int((s.stats.total / goal * 100).rounded()))% of \(formatDuration(goal)) goal"
        }
        return StatCard(symbol: "checkmark", tint: Theme.accent, value: formatDuration(s.stats.total), label: label)
    }

    private var peakCard: some View {
        let label: String
        if let peak = s.stats.peak {
            switch period {
            case .today: label = "Peak hour · \(peak.start.formatted(.dateTime.hour()))"
            case .week: label = "Peak day · \(peak.start.formatted(.dateTime.weekday(.wide)))"
            case .month, .allTime: label = "Peak day · \(peak.start.formatted(.dateTime.day().month(.abbreviated)))"
            }
        } else {
            label = period == .today ? "Peak hour" : "Peak day"
        }
        return StatCard(symbol: "clock", tint: .primary, neutral: true,
                        value: s.stats.peak.map { formatDuration($0.seconds) } ?? "–", label: label)
    }

    private var sessionsCard: some View {
        Button { nav.page = .sessions } label: {
            StatCard(symbol: "play.fill", tint: Theme.palette[1], value: "\(s.stats.sessionCount)",
                     label: s.stats.sessionCount == 1 ? "Session" : "Sessions", showsAll: true)
        }
        .buttonStyle(.plain)
        .help("See every session")
    }

    // MARK: Projects

    private var projectsCard: some View {
        let projects = s.stats.projects
        return VStack(alignment: .leading, spacing: 0) {
            CardHeader(title: "Projects") { nav.page = .projects }
            if projects.isEmpty {
                emptyText.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ZStack {
                    DonutChart(slices: slices)
                    VStack(spacing: 0) {
                        Text("\(projects.count)")
                            .font(.system(size: 34, weight: .semibold)).monospacedDigit()
                            .modifier(NumericTransition())
                        Text(projects.count == 1 ? "project" : "projects")
                            .font(.system(size: 14)).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 144, height: 144)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                VStack(spacing: 10) {
                    ForEach(legend, id: \.key) { row in
                        HStack(spacing: 10) {
                            Dot(color: row.color, size: 10)
                            Text(row.name).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 8)
                            Text(formatDuration(row.seconds)).monospacedDigit()
                            Text(percent(row.seconds))
                                .monospacedDigit().foregroundStyle(.secondary)
                                .lineLimit(1).fixedSize()
                                .frame(minWidth: 40, alignment: .trailing)
                        }
                        .font(.system(size: 14))
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .card()
    }

    private struct LegendRow {
        var key: String
        var name: String
        var seconds: TimeInterval
        var color: Color
    }

    /// The top four, or the top three and "N others".
    private var legend: [LegendRow] {
        let projects = s.stats.projects
        let names = disambiguatedNames(projects.map { (key: $0.key, name: $0.name) })
        let row = { (p: DashboardProject) in
            LegendRow(key: p.key, name: names[p.key] ?? p.name, seconds: p.seconds, color: tracker.color(forProject: p.key))
        }
        if projects.count <= 4 { return projects.map(row) }
        let rest = projects.dropFirst(3)
        return projects.prefix(3).map(row) + [LegendRow(key: "_other", name: "\(rest.count) others",
                                                         seconds: rest.reduce(0) { $0 + $1.seconds },
                                                         color: Color.secondary.opacity(0.5))]
    }

    private var slices: [DonutChart.Slice] { legend.map { DonutChart.Slice(value: $0.seconds, color: $0.color) } }

    private func percent(_ seconds: TimeInterval) -> String {
        guard s.stats.total > 0 else { return "" }
        let p = seconds / s.stats.total * 100
        return p < 1 ? "<1%" : "\(Int(p.rounded()))%"
    }

    // MARK: Activity

    private var activityCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Activity").font(.system(size: 17, weight: .semibold))
                Spacer()
                Text(hoverLabel)
                    .font(.system(size: 13)).monospacedDigit()
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
            }
            .padding(.bottom, 14)
            Divider().opacity(0.6)
            if s.stats.total == 0 {
                emptyText.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                chart.padding(.top, 18)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .card()
    }

    private var hoverLabel: String {
        if let start = s.hovered, let b = s.stats.buckets.first(where: { $0.start == start }) {
            return "\(bucketName(b.start)) · \(formatDuration(b.seconds))"
        }
        switch period.bucket {
        case .hour: return "By hour"
        case .month: return "By month"
        default: return "By day"
        }
    }

    private func bucketName(_ date: Date) -> String {
        switch period {
        case .today: return date.formatted(.dateTime.hour())
        case .week: return date.formatted(.dateTime.weekday(.wide))
        case .month: return date.formatted(.dateTime.weekday(.abbreviated).day())
        case .allTime: return date.formatted(.dateTime.month(.wide).year())
        }
    }

    private var chart: some View {
        let unit = period.bucket
        let top = s.stats.buckets.map(\.seconds).max() ?? 0
        let peakStart = s.stats.buckets.first { $0.seconds == top && top > 0 }?.start
        let hovered = s.hovered
        // Minutes for short periods, hours once a bar passes two hours.
        let inHours = top > 2 * 3600
        let scale: Double = inHours ? 3600 : 60
        return Chart(s.stats.buckets) { b in
            if b.seconds > 0 {
                BarMark(x: .value("Time", b.start, unit: unit), y: .value("Time", b.seconds / scale))
                    .foregroundStyle(b.start == peakStart ? Theme.accent : Theme.accent.opacity(0.55))
                    .cornerRadius(4)
                    .opacity(hovered == nil || hovered == b.start ? 1 : 0.4)
            } else {
                // A faint stub keeps empty hours and days visible.
                BarMark(x: .value("Time", b.start, unit: unit), y: .value("Time", top / scale * 0.04))
                    .foregroundStyle(Color.primary.opacity(0.07))
                    .cornerRadius(3)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3])).foregroundStyle(Color.primary.opacity(0.12))
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(v == 0 ? "0" : inHours ? "\(v.formatted(.number.precision(.fractionLength(0...1))))h" : "\(Int(v))m")
                            .font(.system(size: 12)).foregroundStyle(Color.secondary)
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
                                ui.wrappedValue.hovered = s.stats.buckets.first { $0.start <= date && date < $0.end }?.start
                            }
                        case .ended:
                            ui.wrappedValue.hovered = nil
                        }
                    }
            }
        }
    }

    private var xAxis: some AxisContent {
        let format: Date.FormatStyle
        let stride: Calendar.Component
        let count: Int
        switch period {
        case .today: format = .dateTime.hour(); stride = .hour; count = 6
        case .week: format = .dateTime.weekday(.abbreviated); stride = .day; count = 1
        case .month: format = .dateTime.day(); stride = .day; count = 7
        case .allTime: format = .dateTime.month(.abbreviated); stride = .month; count = max(1, s.stats.buckets.count / 8)
        }
        return AxisMarks(values: .stride(by: stride, count: count)) { _ in
            AxisValueLabel(format: format, centered: false)
                .font(.system(size: 12))
                .foregroundStyle(Color.secondary)
        }
    }

    private var emptyText: some View {
        Text("Nothing tracked \(period == .allTime ? "yet" : period.phrase)")
            .font(.callout).foregroundStyle(.secondary)
    }
}

/// Icon, big figure and one label line: the Dashboard's three stat cards.
struct StatCard: View {
    var symbol: String
    var tint: Color
    var neutral = false
    var value: String
    var label: String
    var showsAll = false

    var body: some View {
        HStack(spacing: 16) {
            IconBadge(symbol: symbol, tint: tint, neutral: neutral)
            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(.system(size: 30, weight: .semibold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .modifier(NumericTransition())
                Text(label).font(.system(size: 14)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if showsAll {
                HStack(spacing: 3) {
                    Text("All")
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                }
                .font(.system(size: 13)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .card(padding: 20)
    }
}
