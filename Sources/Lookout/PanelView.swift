import AppKit
import LookoutCore
import SwiftUI

enum Tab: String, CaseIterable, Identifiable {
    case processes = "Processes", memory = "Memory", fans = "Fans", history = "History"
    var id: String { rawValue }
}

struct PanelView: View {
    /// Fixed: summary, tab picker and footer plus a 380pt tab area when no banner shows.
    static let height: CGFloat = 517

    @State private var monitor = Monitor.shared
    @AppStorage("tab") private var tab: Tab = .processes

    var body: some View {
        VStack(spacing: 0) {
            Summary()
                .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 10)
            if !monitor.orphans.isEmpty || !monitor.alerts.isEmpty {
                Attention().padding(.horizontal, 14).padding(.bottom, 10)
            }
            Picker("", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .padding(.horizontal, 14).padding(.bottom, 8)
            Divider()
            Group {
                switch tab {
                case .processes: ProcessesTab()
                case .memory: MemoryTab()
                case .fans: FansTab()
                case .history: HistoryTab()
                }
            }
            // The tab area takes whatever the banner leaves: the panel itself never changes
            // height. A MenuBarExtra window that resizes while open keeps a stale strip of
            // glass above the content and clips the footer below it.
            .frame(maxHeight: .infinity)
            .layoutPriority(-1)
            Divider()
            Footer().padding(.horizontal, 14).padding(.vertical, 8)
        }
        .frame(width: 400, height: Self.height)
        // Snapshot mode renders into a window that is never shown and opens the panel itself.
        .background { if Snapshot.dir == nil { PanelVisibility { monitor.panelOpen = $0 } } }
    }
}

/// Reports whether the panel is on screen. A MenuBarExtra window keeps its views alive when
/// it closes and never calls onDisappear, so asking SwiftUI would leave Lookout sampling
/// and drawing at full rate forever after the first open. Its window knows.
private struct PanelVisibility: NSViewRepresentable {
    let changed: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> Tracker { Tracker(changed: changed) }
    func updateNSView(_ view: Tracker, context: Context) { view.changed = changed }

    final class Tracker: NSView {
        var changed: @MainActor (Bool) -> Void
        private var observers: [NSObjectProtocol] = []

        init(changed: @escaping @MainActor (Bool) -> Void) {
            self.changed = changed
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { report(false); return }
            // Ordering the panel in or out changes its occlusion state; closing may skip that.
            for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] n in
                    MainActor.assumeIsolated {
                        guard let self, let w = n.object as? NSWindow else { return }
                        self.report(n.name != NSWindow.willCloseNotification && w.isVisible && w.occlusionState.contains(.visible))
                    }
                })
            }
            report(window.isVisible && window.occlusionState.contains(.visible))
        }

        /// After the current view update: this may run while SwiftUI is laying the panel out.
        private func report(_ visible: Bool) {
            DispatchQueue.main.async { [changed] in MainActor.assumeIsolated { changed(visible) } }
        }
    }
}

// MARK: Summary

/// The four figures that answer "is my Mac all right?", each with a meter so the answer
/// reads before the numbers do. Meters stay neutral; colour appears only when a figure
/// needs a look.
private struct Summary: View {
    @State private var monitor = Monitor.shared

    var body: some View {
        let mem = Fmt.split(Fmt.bytes(monitor.memory.used))
        HStack(alignment: .top, spacing: 16) {
            Stat(label: "CPU", value: "\(Int(monitor.cpu.rounded()))", unit: "%", level: monitor.cpu / 100,
                 detail: String(format: "%.1f of %d cores", monitor.machineCores, monitor.cores),
                 tint: monitor.cpu >= 80 ? .critical : monitor.cpu >= 50 ? .attention : nil)
            Stat(label: "Memory", value: mem.value, unit: mem.unit,
                 level: Double(monitor.memory.used) / Double(max(monitor.memory.total, 1)),
                 detail: monitor.memory.pressure == .normal ? "of \(Fmt.bytes(monitor.memory.total))" : "pressure \(monitor.memory.pressure.label.lowercased())",
                 tint: monitor.memory.pressure == .critical ? .critical : monitor.memory.pressure == .warning ? .attention : nil)
            Stat(label: "Fans", value: fanValue, unit: fanValue == "Off" || fanValue == "–" ? "" : "rpm",
                 level: monitor.fans.map(\.level).max(), detail: fanDetail, tint: nil)
            Stat(label: "Temp", value: monitor.temps.cpu.map { "\(Int($0.rounded()))°" } ?? "–", unit: "",
                 level: monitor.temps.cpu.map { $0 / 105 },
                 detail: monitor.temps.gpu.map { "GPU \(Int($0.rounded()))°" } ?? "CPU",
                 tint: (monitor.temps.cpu ?? 0) >= 95 ? .attention : nil)
        }
    }

    private var fanValue: String {
        guard let max = monitor.fans.map(\.rpm).max() else { return "–" }
        return max < 1 ? "Off" : (Int((max / 100).rounded()) * 100).formatted()
    }

    private var fanDetail: String {
        if monitor.fans.isEmpty { return "none" }
        if case .fixed = FanControl.shared.mode { return "fixed speed" }
        if FanControl.shared.held, !FanControl.shared.busy { return "held" }
        return (monitor.fans.map(\.rpm).max() ?? 0) < 1 ? "idle" : "auto"
    }
}

private struct Stat: View {
    let label: String, value: String, unit: String
    /// 0 to 1, or nil when there is nothing to measure.
    let level: Double?
    let detail: String, tint: Color?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(value).font(.system(.title2, design: .rounded).weight(.semibold))
                    .foregroundStyle(tint ?? .primary)
                    .contentTransition(.numericText())
                if !unit.isEmpty {
                    // A word unit gets a hair of space; a symbol (%) sits against the figure.
                    Text(unit).font(.system(.callout, design: .rounded).weight(.medium)).foregroundStyle(.secondary)
                        .padding(.leading, unit.first?.isLetter == true ? 2 : 0)
                }
            }
            .monospacedDigit().lineLimit(1).padding(.top, 1)
            Meter(level: level ?? 0, tint: tint).opacity(level == nil ? 0.4 : 1).padding(.top, 5).padding(.bottom, 5)
            Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A slim capsule meter. Neutral unless the figure it shows needs a look.
struct Meter: View {
    let level: Double
    var tint: Color?
    var height: CGFloat = 3

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                Capsule().fill(tint ?? Color.primary.opacity(0.5))
                    .frame(width: level > 0 ? max(height, g.size.width * min(level, 1)) : 0)
            }
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.25), value: level)
    }
}

// MARK: Attention

/// Orphans and processes above their usual, each with one obvious action, in one quiet
/// tinted group: separate cards would take the list's room and shout twice.
private struct Attention: View {
    @State private var monitor = Monitor.shared

    private struct Item: Identifiable {
        let id: String, icon: String, title: String, detail: String
        let action: String?, run: () -> Void
    }

    private var items: [Item] {
        monitor.orphans.map { o in
            Item(id: "orphan:\(o.root.pid)", icon: "exclamationmark.triangle.fill", title: o.title,
                 detail: "\(Fmt.cpu(o.cpu)) CPU · \(Fmt.bytes(o.memory)) · \(o.tree.count) processes · parent exited\(o.origin.map { " · \($0)" } ?? "")",
                 action: "Quit", run: { monitor.quit(o) })
        } + monitor.alerts.map { a in
            Item(id: "alert:\(a.key)", icon: "flame.fill", title: "\(a.name) is busier than usual", detail: detail(a), action: nil, run: {})
        }
    }

    var body: some View {
        let items = items
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                if i > 0 { Rectangle().fill(Color.attention.opacity(0.18)).frame(height: 1).padding(.leading, 36) }
                AttentionRow(icon: item.icon, title: item.title, detail: item.detail, action: item.action,
                             run: item.run, dismiss: { monitor.dismiss(item.id) })
            }
        }
        .background(Color.attention.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.attention.opacity(0.2), lineWidth: 1))
    }

    private func detail(_ a: Watchdog.Alert) -> String {
        switch a.reason {
        case .aboveUsual(let b): return "\(Fmt.cpu(a.cpu)) now · usually under \(Fmt.cpu(b.p95))"
        case .sustainedNoHistory: return "\(Fmt.cpu(a.cpu)) for 5 min · no history yet"
        }
    }
}

private struct AttentionRow: View {
    let icon: String, title: String, detail: String, action: String?
    let run: () -> Void, dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.attention)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout.weight(.medium)).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if let action { Button(action, action: run).controlSize(.small) }
            DismissButton(action: dismiss)
        }
        .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 6)
    }
}

/// A small ✕ that shows its target on hover, the way macOS notification close buttons do.
private struct DismissButton: View {
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                .foregroundStyle(hover ? Color.primary : Color.secondary)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.primary.opacity(hover ? 0.1 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Ignore until it changes")
        .accessibilityLabel("Dismiss")
    }
}

// MARK: Footer

private struct Footer: View {
    @State private var loginItem = LoginItem.enabled

    var body: some View {
        HStack {
            FooterLink(title: "Activity Monitor", icon: "arrow.up.forward") {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
            }
            .help("Open Activity Monitor")
            Spacer()
            Menu {
                Toggle("Open at Login", isOn: Binding(get: { loginItem }, set: { LoginItem.set($0); loginItem = LoginItem.enabled }))
                Button("Show History File") { NSWorkspace.shared.activateFileViewerSelecting([Monitor.dataDir.appendingPathComponent("history.sqlite")]) }
                if FanControl.shared.installed { Button("Remove Fan Helper…") { FanControl.shared.uninstall() } }
                Divider()
                Button("Quit Lookout") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "gearshape")
            }
            .help("Settings")
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
        .font(.callout)
    }
}

/// A quiet text button that brightens on hover, like the links at the foot of system menus.
private struct FooterLink: View {
    let title: String, icon: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(title)
                Image(systemName: icon).font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(hover ? Color.primary : Color.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}
