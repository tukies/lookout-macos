import AppKit
import LookoutCore
import SwiftUI

/// One visible line: a process, how deep it sits, and the figures it shows (its whole
/// subtree when grouped).
struct RowItem: Identifiable {
    let proc: Proc
    let depth: Int
    let cpu: Double
    let memory: UInt64
    /// Processes in its subtree, itself included.
    let count: Int
    let hasChildren: Bool
    let ended: Bool
    var id: Int32 { proc.pid }
}

/// The list keeps still while you use it: no reordering while the pointer is over it or a
/// row is open, and even then a row only moves when it is clearly bigger than the one above
/// (StableOrder). Ended processes stay in place, dimmed, until the list unfreezes.
/// Grouped, each process sits under its parent; a group shows the totals of everything in it.
struct ProcessesTab: View {
    @State private var monitor = Monitor.shared
    @AppStorage("sortByMemory") private var byMemory = false
    @AppStorage("grouped") private var grouped = true
    @State private var query = ""
    @State private var expanded: Int32?
    @State private var open = Set<Int32>()
    @State private var hovering = false
    @State private var order = StableOrder<Int32>()
    @State private var childOrders: [Int32: StableOrder<Int32>] = [:]
    @State private var lastSeen: [Int32: RowItem] = [:]
    @State private var items: [RowItem] = []

    private static let limit = 40

    private var treeMode: Bool { grouped && query.isEmpty }

    private var frozen: Bool {
        hovering || expanded.map { pid in monitor.processes.contains { $0.pid == pid } } == true
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                SearchField(text: $query, prompt: "Filter processes")
                IconToggle(isOn: $grouped, icon: "list.bullet.indent",
                           help: grouped ? "Grouped under parent processes. Click for a flat list." : "Flat list. Click to group under parent processes.")
            }
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 6)
            // Column headers sort, as in Activity Monitor; the left side says what the list is doing.
            HStack(spacing: 6) {
                Group {
                    if frozen {
                        Label("Order paused", systemImage: "pause.fill").help("Rows hold still while the pointer is over the list")
                    } else {
                        Text(query.isEmpty ? "\(monitor.processes.count) processes" : "\(items.count) matching")
                    }
                }
                .font(.caption).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
                Spacer()
                SortHeader(title: "CPU", active: !byMemory) { byMemory = false }.frame(width: 52, alignment: .trailing)
                SortHeader(title: "Memory", active: byMemory) { byMemory = true }.frame(width: 62, alignment: .trailing)
            }
            .padding(.leading, 16).padding(.trailing, 14).padding(.bottom, 4)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(items) { item in
                        ProcessRow(item: item, expanded: expanded == item.id, open: open.contains(item.id),
                                   toggle: { withAnimation(.easeOut(duration: 0.15)) { expanded = expanded == item.id ? nil : item.id } },
                                   toggleOpen: { toggleOpen(item.id) })
                    }
                }
                .padding(.horizontal, 8)
            }
            .onHover { hovering = $0 }
        }
        .onAppear { refresh(reset: true) }
        .onDisappear { hovering = false; expanded = nil }
        // The panel can close and reopen without this view disappearing: start fresh each time.
        .onChange(of: monitor.panelOpen) { if monitor.panelOpen { refresh(reset: true) } else { hovering = false; expanded = nil } }
        .onChange(of: monitor.processes) { refresh() }
        .onChange(of: frozen) { if !frozen { refresh() } }
        .onChange(of: query) { refresh(reset: true) }
        .onChange(of: byMemory) { refresh(reset: true) }
        .onChange(of: grouped) { refresh(reset: true) }
    }

    private func toggleOpen(_ pid: Int32) {
        if open.contains(pid) { open.remove(pid) } else { open.insert(pid) }
        // Opening a group is your own action: its rows are laid out now, even while frozen.
        // Everything else keeps its place: the pointer is on the list.
        refresh()
    }

    private func newOrder() -> StableOrder<Int32> {
        byMemory ? StableOrder(relative: 1.15, absolute: 20) : StableOrder(relative: 1.25, absolute: 0.5)
    }

    private func value(cpu: Double, memory: UInt64) -> Double { byMemory ? Double(memory) / 1_048_576 : cpu }

    private func refresh(reset: Bool = false, force: Bool = false) {
        if reset { order = newOrder(); childOrders = [:] }
        let hold = frozen && !reset && !force
        var built: [RowItem] = []
        var seen: [Int32: RowItem] = [:]

        if treeMode {
            let forest = ProcessForest(monitor.processes)
            var next = order
            next.update(values: Dictionary(uniqueKeysWithValues: forest.roots.compactMap { pid in forest[pid].map { (pid, value(cpu: $0.cpu, memory: $0.memory)) } }),
                        limit: Self.limit, frozen: hold)
            var nextChildren = childOrders.filter { open.contains($0.key) }
            func emit(_ pid: Int32, depth: Int) {
                let item: RowItem
                if let n = forest[pid] {
                    item = RowItem(proc: n.proc, depth: depth, cpu: n.cpu, memory: n.memory, count: n.count, hasChildren: !n.children.isEmpty, ended: false)
                } else if let old = lastSeen[pid] {
                    item = RowItem(proc: old.proc, depth: depth, cpu: 0, memory: 0, count: 1, hasChildren: false, ended: true)
                } else { return }
                built.append(item)
                seen[pid] = item
                guard open.contains(pid), let n = forest[pid] else { return }
                var o = nextChildren[pid] ?? newOrder()
                o.update(values: Dictionary(uniqueKeysWithValues: n.children.compactMap { c in forest[c].map { (c, value(cpu: $0.cpu, memory: $0.memory)) } }),
                         limit: 500, frozen: hold && nextChildren[pid] != nil)
                nextChildren[pid] = o
                for c in o.ids { emit(c, depth: depth + 1) }
            }
            for r in next.ids { emit(r, depth: 0) }
            order = next
            childOrders = nextChildren
        } else {
            var list = monitor.processes
            if !query.isEmpty {
                list = list.filter { $0.name.localizedCaseInsensitiveContains(query) || ($0.appName?.localizedCaseInsensitiveContains(query) ?? false) }
            }
            let live = Dictionary(list.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
            var next = order
            next.update(values: live.mapValues { value(cpu: $0.cpu, memory: $0.memory) }, limit: Self.limit, frozen: hold)
            for pid in next.ids {
                let item: RowItem
                if let p = live[pid] { item = RowItem(proc: p, depth: 0, cpu: p.cpu, memory: p.memory, count: 1, hasChildren: false, ended: false) }
                else if let old = lastSeen[pid] { item = RowItem(proc: old.proc, depth: 0, cpu: 0, memory: 0, count: 1, hasChildren: false, ended: true) }
                else { continue }
                built.append(item)
                seen[pid] = item
            }
            order = next
        }
        // Snapshot mode: open the first two groups so the tree shows in the images.
        if Snapshot.dir != nil, treeMode, open.isEmpty, built.contains(where: \.hasChildren) {
            open = Set(built.filter(\.hasChildren).prefix(2).map(\.id))
            lastSeen = seen
            return refresh(force: true)
        }
        // Remember what is shown, so a row that ends can stay put until the list unfreezes.
        lastSeen = seen
        if built.map(\.id) != items.map(\.id) {
            withAnimation(reset ? nil : .easeInOut(duration: 0.3)) { items = built }
        } else {
            items = built
        }
        if let e = expanded, seen[e] == nil { expanded = nil }
        open = open.filter { seen[$0] != nil }
    }
}

private struct ProcessRow: View {
    let item: RowItem
    let expanded: Bool
    let open: Bool
    let toggle: () -> Void
    let toggleOpen: () -> Void
    @State private var monitor = Monitor.shared
    @State private var hover = false

    private var p: Proc { item.proc }

    /// Under its app, "Google Chrome Helper (GPU)" says no more than "Helper (GPU)".
    private var displayName: String {
        guard item.depth > 0, let app = p.appName, p.name.hasPrefix(app + " ") else { return p.name }
        return String(p.name.dropFirst(app.count + 1))
    }

    /// "Part of Google Chrome." under Google Chrome repeats the row above it.
    private func subtitle(_ note: Explanation?) -> String? {
        guard let note else { return nil }
        if item.depth > 0, let app = p.appName, note.what == "Part of \(app)." { return nil }
        return note.what
    }

    var body: some View {
        let note = monitor.explanation(p)
        let orphan = monitor.isOrphaned(p.pid)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                // Disclosure arrow, or the same space, so names line up at each depth.
                Group {
                    if item.hasChildren {
                        Button(action: toggleOpen) {
                            Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                                .rotationEffect(.degrees(open ? 90 : 0))
                                .frame(width: 14, height: 20).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help(open ? "Hide child processes" : "Show \(item.count - 1) child processes")
                    } else {
                        Color.clear.frame(width: 14, height: 20)
                    }
                }
                icon.frame(width: 20, height: 20)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(displayName).font(.callout).lineLimit(1).truncationMode(.middle).help(p.name)
                        if item.hasChildren && !open {
                            Text("\(item.count)").font(.caption2.weight(.medium)).monospacedDigit().foregroundStyle(.secondary)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Color.primary.opacity(0.08), in: Capsule())
                                .help("\(item.count) processes in this group")
                        }
                        if orphan != nil { Image(systemName: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(Color.attention).help("Its parent has exited") }
                    }
                    if !(expanded && !item.ended), let line = subtitle(note) { Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 6)
                if item.ended {
                    Text("Ended").font(.callout).foregroundStyle(.secondary).frame(width: 114, alignment: .trailing)
                } else {
                    Text(Fmt.cpu(item.cpu)).font(.callout).monospacedDigit().foregroundStyle(Color.load(item.cpu) == .secondary ? .primary : Color.load(item.cpu))
                        .frame(width: 52, alignment: .trailing)
                        .contentTransition(.numericText())
                    Text(Fmt.bytes(item.memory)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        .frame(width: 62, alignment: .trailing)
                }
            }
            .padding(.vertical, 5).padding(.leading, 2 + Double(item.depth) * 16).padding(.trailing, 6)
            .contentShape(Rectangle())
            .onTapGesture(perform: toggle)
            if expanded && !item.ended {
                Detail(p: p, group: item.count > 1 ? item : nil, note: note, orphan: orphan)
                    .padding(.leading, 56 + Double(item.depth) * 16).padding(.trailing, 6).padding(.bottom, 8)
            }
        }
        .background(Color.primary.opacity(expanded ? 0.06 : hover ? 0.035 : 0), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onHover { hover = $0 }
        .opacity(item.ended ? 0.45 : 1)
    }

    @ViewBuilder private var icon: some View {
        if let i = Icons.icon(for: p) { Image(nsImage: i).resizable() }
        else {
            Image(systemName: Icons.isSystem(p) ? "gearshape" : "terminal").foregroundStyle(.secondary)
        }
    }
}

/// What an open row adds: a verdict, three lines of facts, where it lives, and what you
/// can do. Figures the row already shows are not repeated; the command line waits
/// behind a disclosure.
private struct Detail: View {
    let p: Proc
    let group: RowItem?
    let note: Explanation?
    let orphan: Orphan?
    @State private var monitor = Monitor.shared
    @State private var showCommand = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let note {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    VerdictTag(verdict: note.verdict)
                    Text(note.what).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                // A group's row shows its totals; here, the process on its own.
                if group != nil { fact([("On its own", "\(Fmt.cpu(p.cpu)) CPU · \(Fmt.bytes(p.memory))")]).lineLimit(1) }
                usualLine.lineLimit(1).truncationMode(.tail)
                fact([("Running", Fmt.ago(p.started)), parent, ("PID", pid)]).lineLimit(1).truncationMode(.tail)
            }
            .font(.caption)
            .textSelection(.enabled)
            if !p.path.isEmpty || command != nil { location }
            actions
        }
    }

    // MARK: Facts

    /// "Key value · Key value": keys quiet, values plain, one line.
    private func fact(_ pairs: [(String, String)]) -> Text {
        pairs.enumerated().reduce(Text("")) { line, e in
            line + (e.offset > 0 ? Text("  ·  ").foregroundStyle(.tertiary) : Text(""))
                 + Text(e.element.0 + " ").foregroundStyle(.secondary) + Text(e.element.1)
        }
    }

    /// Its usual CPU, turned orange with "above usual" when it is running well over it now,
    /// by the same measure the alerts use.
    private var usualLine: Text {
        guard let b = monitor.baseline(p), b.minutes >= 30 else { return fact([("Usually", "not known yet")]) }
        let span = b.minutes < 60 ? "\(b.minutes) min" : b.minutes < 2880 ? "\(b.minutes / 60) h" : "\(b.minutes / 1440) days"
        let above = Watchdog.threshold(b).map { p.cpu >= $0 } ?? false
        let value = Text("\(Fmt.cpu(b.median)), at most \(Fmt.cpu(b.p95))") + (above ? Text(", above usual now") : Text(""))
        return (Text("Usually ").foregroundStyle(.secondary) + value.foregroundStyle(above ? Color.attention : .primary)
                + Text("  ·  ").foregroundStyle(.tertiary) + Text("History ").foregroundStyle(.secondary) + Text(span))
    }

    private var parent: (String, String) {
        if p.ppid == 1 { return orphan != nil ? ("Parent", "exited") : ("Started by", "launchd") }
        return ("Started by", monitor.processes.first { $0.pid == p.ppid }?.name ?? "pid \(p.ppid)")
    }

    private var pid: String { "\(p.pid)\(p.uid == 0 ? " (root)" : p.uid != getuid() ? " (another user)" : "")" }

    private var command: String? {
        guard let a = monitor.args[p.pid], a.count > 1 else { return nil }
        return a.joined(separator: " ")
    }

    // MARK: Where it lives

    private var location: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !p.path.isEmpty {
                HStack(spacing: 4) {
                    Text(p.path).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(p.path)
                    Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p.path)]) } label: {
                        Image(systemName: "folder").font(.system(size: 11))
                    }
                    .buttonStyle(.borderless).help("Show in Finder")
                }
            }
            if let command {
                Button { withAnimation(.easeOut(duration: 0.15)) { showCommand.toggle() } } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
                            .rotationEffect(.degrees(showCommand ? 90 : 0))
                        Text("Command line")
                    }
                    .font(.caption).foregroundStyle(.secondary).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if showCommand {
                    Text(command).font(.caption.monospaced()).textSelection(.enabled).lineLimit(8)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
        }
    }

    // MARK: Actions

    @ViewBuilder private var actions: some View {
        if p.uid == getuid() && monitor.canQuit(p) {
            HStack(spacing: 6) {
                Button("Quit") { monitor.kill(p) }
                Button("Force Quit") { monitor.kill(p, force: true) }.help("Ends it at once. Unsaved work is lost.")
                if let o = orphan, o.root.pid != p.pid { Button("Quit Whole Tree") { monitor.quit(o) } }
            }
            .controlSize(.small)
        } else {
            // Say why there is no Quit, rather than leaving a gap.
            Text(p.isSessionCritical ? "Quitting this would log you out, so Lookout won't."
                 : p.uid == 0 ? "Runs as root, so only macOS can quit it."
                 : p.uid != getuid() ? "Belongs to another user." : "This is Lookout.")
                .font(.caption).foregroundStyle(.tertiary)
        }
    }
}

/// The verdict as a small coloured tag: how much to worry before reading the sentence.
private struct VerdictTag: View {
    let verdict: Explanation.Verdict

    private var color: Color {
        switch verdict {
        case .keep: return .attention
        case .safe: return .green
        case .wait: return .blue
        case .yours: return .secondary
        }
    }

    var body: some View {
        Text(verdict.rawValue).font(.caption2.weight(.semibold)).foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 1.5)
            .background(color.opacity(0.13), in: Capsule())
            .fixedSize()
    }
}

// MARK: Controls

/// A filter field drawn like the system's toolbar search: a soft well, a magnifier, a
/// clear button once there is text, and the accent ring while focused.
struct SearchField: View {
    @Binding var text: String
    let prompt: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            TextField(prompt, text: $text).textFieldStyle(.plain).font(.callout).focused($focused)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)) }
                    .buttonStyle(.plain).foregroundStyle(.tertiary).help("Clear")
            }
        }
        .padding(.horizontal, 7).frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(Color.accentColor.opacity(focused ? 0.6 : 0), lineWidth: 2))
        .animation(.easeOut(duration: 0.15), value: focused)
    }
}

/// An icon button that stays lit while on.
struct IconToggle: View {
    @Binding var isOn: Bool
    let icon: String, help: String
    @State private var hover = false

    var body: some View {
        Button { isOn.toggle() } label: {
            Image(systemName: icon).font(.system(size: 12, weight: .medium))
                .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
                .frame(width: 28, height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isOn ? Color.accentColor.opacity(0.15) : Color.primary.opacity(hover ? 0.1 : 0.06)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }
        .help(help).accessibilityLabel("Group by parent").accessibilityValue(isOn ? "On" : "Off")
    }
}

/// A column title that sorts the list by that column.
private struct SortHeader: View {
    let title: String, active: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 2) {
                Text(title)
                // Only the sorted column carries the chevron, so every title ends flush with its figures.
                if active { Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)) }
            }
            .font(.caption.weight(active ? .semibold : .regular))
            .foregroundStyle(active || hover ? Color.primary : Color.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }
        .help("Sort by \(title)")
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
