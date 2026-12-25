import Charts
import LookoutCore
import SwiftUI

// MARK: Memory

struct MemoryTab: View {
    @State private var monitor = Monitor.shared
    /// App names in display order; moves only on a clear lead (10% and 20 MB), and not at
    /// all while the pointer is over the list, so a force-quit row stays put as "Ended".
    @State private var appOrder = StableOrder<String>(relative: 1.1, absolute: 20)
    @State private var hoveringList = false
    @State private var hoveredRow: String?
    @State private var lastSeen: [String: AppMemory] = [:]

    private struct Part: Identifiable { let name: String; let bytes: UInt64; let color: Color; let note: String; var id: String { name } }

    private var parts: [Part] {
        let m = monitor.memory
        return [
            // Orange is kept for "needs a look" everywhere else, so no part of memory wears it.
            Part(name: "Apps", bytes: m.app, color: .blue, note: "What running apps asked for"),
            Part(name: "Wired", bytes: m.wired, color: .indigo, note: "macOS itself; can't be freed"),
            Part(name: "Compressed", bytes: m.compressed, color: .teal, note: "Squeezed to avoid swapping"),
            Part(name: "Cached files", bytes: m.cached, color: .primary.opacity(0.3), note: "Reused files; freed on demand"),
            Part(name: "Free", bytes: m.free, color: .primary.opacity(0.08), note: ""),
        ]
    }

    /// Memory by app: every helper of an app counted under the app.
    private struct AppMemory {
        let name: String; let bytes: UInt64; let count: Int; let proc: Proc
        /// Your own processes in the group: the ones a click can force quit.
        let killable: [Proc]
        /// Grouped under an app bundle, rather than by a bare process name like `zsh`.
        let isApp: Bool
    }

    private var appGroups: [String: AppMemory] {
        let groups: [String: [Proc]] = Dictionary(grouping: monitor.processes) { $0.appName ?? $0.name }
        var out: [String: AppMemory] = [:]
        for (name, procs) in groups {
            let total = procs.reduce(UInt64(0)) { $0 + $1.memory }
            let mine = procs.filter { $0.uid == getuid() && Monitor.shared.canQuit($0) }
            out[name] = AppMemory(name: name, bytes: total, count: procs.count, proc: procs.max { $0.memory < $1.memory }!,
                                  killable: mine, isApp: procs.contains { $0.appName != nil })
        }
        return out
    }

    private var byApp: [(app: AppMemory, ended: Bool)] {
        let groups = appGroups
        return appOrder.ids.compactMap { name in groups[name].map { ($0, false) } ?? lastSeen[name].map { ($0, true) } }
    }

    private func reorder() {
        let groups = appGroups
        var next = appOrder
        next.update(values: groups.mapValues { Double($0.bytes) / 1_048_576 }, limit: 12, frozen: hoveringList)
        if next != appOrder { withAnimation(.easeInOut(duration: 0.3)) { appOrder = next } }
        lastSeen = Dictionary(uniqueKeysWithValues: appOrder.ids.compactMap { n in (groups[n] ?? lastSeen[n]).map { (n, $0) } })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GeometryReader { g in
                    HStack(spacing: 1) {
                        ForEach(parts) { part in
                            part.color.frame(width: max(0, g.size.width * Double(part.bytes) / Double(max(monitor.memory.total, 1)) - 1))
                        }
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 8)
                .accessibilityElement().accessibilityLabel("Memory: \(Fmt.bytes(monitor.memory.used)) used of \(Fmt.bytes(monitor.memory.total))")
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                    ForEach(parts.dropLast()) { part in
                        GridRow {
                            Circle().fill(part.color).frame(width: 8, height: 8)
                            Text(part.name)
                            Text(Fmt.bytes(part.bytes)).monospacedDigit().gridColumnAlignment(.trailing)
                            Text(part.note).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .font(.caption)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        Circle().fill(pressureColor).frame(width: 7, height: 7)
                        Text("Pressure").font(.callout.weight(.medium))
                        Spacer()
                        Text(monitor.memory.pressure.label).font(.callout.weight(.semibold))
                            .foregroundStyle(monitor.memory.pressure == .normal ? Color.primary : pressureColor)
                    }
                    Text(pressureNote).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Text(monitor.memory.swapUsed == 0 ? "No swap in use." : "\(Fmt.bytes(monitor.memory.swapUsed)) of swap in use.").font(.caption).foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 0) {
                    Text("By app").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.bottom, 4)
                    ForEach(byApp, id: \.app.name) { row in
                        AppRow(app: row.app, ended: row.ended, hovered: hoveredRow == row.app.name)
                            .onHover { inside in hoveredRow = inside ? row.app.name : (hoveredRow == row.app.name ? nil : hoveredRow) }
                    }
                }
                .onHover { hoveringList = $0 }
            }
            .padding(14)
        }
        .onAppear(perform: reorder)
        .onDisappear { hoveringList = false; hoveredRow = nil }
        .onChange(of: monitor.panelOpen) { if monitor.panelOpen { reorder() } else { hoveringList = false; hoveredRow = nil } }
        .onChange(of: monitor.processes) { reorder() }
        .onChange(of: hoveringList) { if !hoveringList { reorder() } }
    }

    /// One app's memory. Hover shows a force-quit button: one click ends every process of
    /// yours in the app, at once (SIGKILL), with no dialog. A group that is only a process
    /// name (every `zsh` or `node` of yours, across terminals) asks for a second click.
    private struct AppRow: View {
        let app: AppMemory
        let ended: Bool
        let hovered: Bool
        @State private var armed = false

        var body: some View {
            HStack(spacing: 8) {
                if let i = Icons.icon(for: app.proc) { Image(nsImage: i).resizable().frame(width: 16, height: 16) }
                else { Image(systemName: Icons.isSystem(app.proc) ? "gearshape" : "terminal").frame(width: 16).foregroundStyle(.secondary) }
                Text(app.name).lineLimit(1)
                if app.count > 1 && !ended { Text("\(app.count) processes").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                if ended {
                    Text("Ended").foregroundStyle(.secondary)
                } else {
                    if hovered && !app.killable.isEmpty {
                        if armed {
                            Button("Force quit \(app.killable.count)?") { Monitor.shared.forceQuit(app.killable); armed = false }
                                .buttonStyle(.borderless).foregroundStyle(Color.critical)
                                .help("Ends every \(app.name) process of yours. Unsaved work is lost.")
                        } else {
                            Button { if app.isApp { Monitor.shared.forceQuit(app.killable) } else { armed = true } } label: {
                                Image(systemName: "xmark.circle.fill").font(.body).foregroundStyle(Color.critical)
                            }
                            .buttonStyle(.borderless)
                            .help(app.killable.count == 1 ? "Force quit \(app.name)"
                                  : "Force quit \(app.name) (\(app.killable.count) processes). Unsaved work is lost.")
                        }
                    }
                    Text(Fmt.bytes(app.bytes)).monospacedDigit()
                }
            }
            .font(.callout).padding(.vertical, 3).padding(.horizontal, 4)
            .background(hovered && !ended ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .opacity(ended ? 0.45 : 1)
            .contentShape(Rectangle())
            .onChange(of: hovered) { if !hovered { armed = false } }
        }
    }

    private var pressureColor: Color {
        switch monitor.memory.pressure {
        case .normal: return .green
        case .warning: return .attention
        case .critical: return .critical
        }
    }

    private var pressureNote: String {
        switch monitor.memory.pressure {
        case .normal: return "Full-looking memory is fine: macOS keeps it busy with caches on purpose. Pressure is what matters."
        case .warning: return "macOS is compressing and swapping to keep up. Quitting the biggest apps below will help."
        case .critical: return "Memory is short and the Mac will feel slow. Quit something large."
        }
    }
}

// MARK: Fans

struct FansTab: View {
    @State private var monitor = Monitor.shared
    @State private var control = FanControl.shared
    @State private var target: Double = 3500

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if monitor.fans.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("No fans").font(.callout.weight(.medium))
                        Text("This Mac is cooled without fans, so there is nothing to show or set.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    VStack(spacing: 14) {
                        ForEach(monitor.fans) { FanRow(fan: $0, count: monitor.fans.count) }
                    }
                    Divider()
                    controls
                }
            }
            .padding(14)
        }
        .onAppear(perform: syncTarget)
        .onChange(of: monitor.panelOpen) { if monitor.panelOpen { syncTarget() } }
    }

    private func syncTarget() {
        if case .fixed(let r) = control.mode { target = r }
        else if let f = monitor.fans.first { target = max(f.min, min(f.max, (f.min + f.max) / 2)) }
    }

    /// Whole hundreds, inside the first fan's range: what the helper will be asked for.
    private func settle(_ v: Double, _ f: Fan) -> Double { min(max((v / 100).rounded() * 100, f.min), f.max) }

    @ViewBuilder private var controls: some View {
        if !control.installed {
            VStack(alignment: .leading, spacing: 6) {
                Text("Fan control").font(.callout.weight(.medium))
                Text("Setting fan speed needs a small helper that runs as administrator. It's installed once and can only change fans. macOS will ask for your password.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Install Fan Helper…") { control.install() }.disabled(control.busy).padding(.top, 2)
            }
        } else if let f = monitor.fans.first {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("Speed").font(.callout.weight(.medium))
                    // Same footprint busy or not, so the control beside it never shifts.
                    ProgressView().controlSize(.mini).opacity(control.busy ? 1 : 0)
                    Spacer()
                    Picker("", selection: Binding(get: { control.mode == .auto }, set: { control.set($0 ? .auto : .fixed(target)) })) {
                        Text("Auto").tag(true)
                        Text("Fixed").tag(false)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small).disabled(control.busy)
                }
                if control.mode == .auto {
                    if control.held && !control.busy {
                        // Fans that say Auto but can't speed up: worth a warning, and one way out.
                        HStack(spacing: 8) {
                            Label("Something is holding the fans, so macOS can't speed them up.", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption).foregroundStyle(Color.attention).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Button("Release") { control.set(.auto) }.controlSize(.small)
                                .help("Hand every fan back to macOS")
                        }
                    } else {
                        Text(control.held ? "Handing the fans back to macOS…" : "macOS controls the fans, as it does by default.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    HStack(spacing: 10) {
                        // A fan whose limits could not be read has no range to slide over.
                        if f.max > f.min {
                            Slider(value: $target, in: f.min...f.max) { editing in
                                if !editing { target = settle(target, f); control.set(.fixed(target)) }
                            }
                            .controlSize(.small)
                        }
                        Text(Fmt.rpm(settle(target, f))).font(.callout.weight(.medium)).monospacedDigit()
                            .frame(width: 76, alignment: .trailing)
                    }
                    HStack(spacing: 6) {
                        Button("Quiet") { target = f.min; control.set(.fixed(f.min)) }
                        Button("Medium") { target = settle((f.min + f.max) / 2, f); control.set(.fixed(target)) }
                        Button("Max") { target = f.max; control.set(.fixed(f.max)) }
                    }
                    .controlSize(.small)
                    Text("All fans follow this speed. They go back to Auto when Lookout quits.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if control.helperOutdated {
                    HStack(spacing: 8) {
                        Text("The fan helper is from another version of Lookout. macOS will ask for your password to update it.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button("Update…") { control.install() }.controlSize(.small).disabled(control.busy)
                    }
                }
            }
        }
        if let e = control.error {
            Label(e, systemImage: "exclamationmark.circle.fill").font(.caption).foregroundStyle(Color.critical)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct FanRow: View {
    let fan: Fan
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(count == 2 ? (fan.index == 0 ? "Left fan" : "Right fan") : "Fan \(fan.index + 1)").font(.callout.weight(.medium))
                Text(fan.manual ? "Fixed" : "Auto").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(fan.rpm < 1 ? "Off" : Fmt.rpm(fan.rpm)).font(.callout.weight(.medium)).monospacedDigit()
                    .contentTransition(.numericText())
            }
            // Accent while you hold the speed, neutral while macOS does.
            Meter(level: fan.level, tint: fan.manual ? .accentColor : nil, height: 5)
            Text(fan.max > fan.min ? "\(Fmt.rpm(fan.min).dropLast(4))–\(Fmt.rpm(fan.max))" : "Range unknown")
                .font(.caption2).foregroundStyle(.tertiary).monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: History

struct HistoryTab: View {
    @State private var monitor = Monitor.shared
    @AppStorage("historyHours") private var hours = 24
    /// What is drawn, with the span it was read for: nil until the first read arrives, and
    /// kept while another span loads.
    @State private var shown: Loaded?

    private struct Loaded: Sendable {
        let hours: Int, since: Date
        let summary: HistorySummary
        let top: [(name: String, key: String, avgCPU: Double, minutes: Int)]
    }

    /// Reads again when the span changes and each time the panel opens.
    private struct Request: Equatable { let hours: Int, open: Bool }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(hours == 1 ? "Last hour" : hours == 24 ? "Last 24 hours" : "Last 7 days").font(.callout.weight(.medium))
                    Spacer()
                    Picker("", selection: $hours) {
                        Text("1 h").tag(1); Text("24 h").tag(24); Text("7 d").tag(168)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
                }
                if let shown { content(shown) }
                else if monitor.history == nil {
                    Text("The history file can't be opened.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(14)
        }
        // Snapshot mode draws at once and quits: it can't wait for a read in the background.
        .onAppear { if let h = monitor.history, Snapshot.dir != nil { shown = Self.read(h, hours: hours) } }
        .task(id: Request(hours: hours, open: monitor.panelOpen)) {
            guard monitor.panelOpen, Snapshot.dir == nil, let h = monitor.history else { return }
            // History grows a minute at a time: follow it while the panel is open, and only then.
            while !Task.isCancelled {
                let hours = hours
                let loaded = await Task.detached(priority: .userInitiated) { Self.read(h, hours: hours) }.value
                // The span changed or the panel closed meanwhile: a newer read is on its way.
                if Task.isCancelled { return }
                shown = loaded
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
    }

    /// Can take seconds over a week of rows, so never on the main thread.
    nonisolated private static func read(_ h: History, hours: Int) -> Loaded {
        let since = Date().addingTimeInterval(-Double(hours) * 3600)
        h.flush()
        return Loaded(hours: hours, since: since, summary: HistorySummary(h.system(since: since)), top: h.top(since: since, limit: 10))
    }

    @ViewBuilder private func content(_ shown: Loaded) -> some View {
        let s = shown.summary, cores = Double(monitor.cores)
        if s.points.count < 2 {
            Text("History builds up a minute at a time. Check back soon.").font(.caption).foregroundStyle(.secondary)
        } else {
            TimeChart(title: "CPU", summary: "avg \(Int((s.averageCPU / cores).rounded()))% · peak \(Int((s.peakCPU / cores).rounded()))%",
                      points: s.points.map { ($0.at, $0.cpu / cores) }, domain: 0...100, ticks: [0, 50, 100], unit: "%",
                      color: .accentColor, since: shown.since, hours: shown.hours, height: 96)
            let temps = s.points.compactMap { r in r.temp.map { (r.at, $0) } }
            if temps.count >= 2, let peak = s.peakTemp {
                let lo = ((temps.map(\.1).min() ?? 0) / 10).rounded(.down) * 10
                // Room for the true peak, though the averaged line may not reach it.
                let hi = max(lo + 20, (peak / 10).rounded(.up) * 10)
                // A warm hue for heat; it is a reading, not a warning.
                TimeChart(title: "Temperature", summary: "peak \(Int(peak.rounded()))°",
                          points: temps, domain: lo...hi, ticks: [lo, hi], unit: "°",
                          color: .orange, since: shown.since, hours: shown.hours, height: 64)
            }
        }
        VStack(alignment: .leading, spacing: 2) {
            Text("Heaviest, on average").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.bottom, 4)
            let peak = max(shown.top.map(\.avgCPU).max() ?? 1, 0.1)
            ForEach(shown.top, id: \.key) { t in
                HStack {
                    Text(t.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text(Fmt.cpu(t.avgCPU)).monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.callout).padding(.horizontal, 6).frame(height: 22)
                // Each row's share of the heaviest, drawn behind it.
                .background(alignment: .leading) {
                    GeometryReader { g in
                        RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.accentColor.opacity(0.1))
                            .frame(width: max(4, g.size.width * t.avgCPU / peak))
                    }
                }
                .help(t.key)
            }
        }
    }
}

/// One measure over the chosen span: a titled header with its summary, a line over a soft
/// fill, horizontal guides only, and a time axis pinned to the span so labels never clip.
private struct TimeChart: View {
    let title: String, summary: String
    let points: [(Date, Double)]
    let domain: ClosedRange<Double>, ticks: [Double], unit: String
    let color: Color
    let since: Date, hours: Int, height: CGFloat

    /// Days for a week, hours for a day, hours and minutes for the last hour.
    private var timeFormat: Date.FormatStyle {
        hours > 24 ? .dateTime.weekday(.abbreviated) : hours == 1 ? .dateTime.hour().minute() : .dateTime.hour()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text(summary).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Chart {
                ForEach(points, id: \.0) { p in
                    AreaMark(x: .value("Time", p.0), yStart: .value("Base", domain.lowerBound), yEnd: .value(title, p.1))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(LinearGradient(colors: [color.opacity(0.22), color.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("Time", p.0), y: .value(title, p.1))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
            }
            .chartXScale(domain: since...Date())
            .chartYScale(domain: domain)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisValueLabel(format: timeFormat, collisionResolution: .greedy)
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: ticks) { v in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Color.primary.opacity(0.12))
                    // One width for every chart's labels, so stacked charts share a time axis.
                    AxisValueLabel { Text("\(Int(v.as(Double.self) ?? 0))\(unit)").monospacedDigit().lineLimit(1).fixedSize().frame(width: 36, alignment: .leading) }
                }
            }
            .frame(height: height)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(summary)")
    }
}
