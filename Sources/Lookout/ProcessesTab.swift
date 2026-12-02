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
            HStack(spacing: 8) {
                TextField("Filter", text: $query).textFieldStyle(.roundedBorder).controlSize(.small)
                Image(systemName: "pause.fill").font(.caption2).foregroundStyle(.secondary)
                    .opacity(frozen ? 1 : 0)
                    .help("Order is paused while the pointer is over the list")
                Toggle(isOn: $grouped) { Image(systemName: "list.bullet.indent") }
                    .toggleStyle(.button).controlSize(.small)
                    .help(grouped ? "Grouped under parent processes" : "Flat list")
                Picker("", selection: $byMemory) {
                    Text("CPU").tag(false)
                    Text("Memory").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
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

    private var p: Proc { item.proc }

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
                        Text(p.name).font(.callout).lineLimit(1).truncationMode(.middle)
                        if item.hasChildren && !open {
                            Text("\(item.count)").font(.caption2.weight(.medium)).monospacedDigit().foregroundStyle(.secondary)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Color.primary.opacity(0.08), in: Capsule())
                                .help("\(item.count) processes in this group")
                        }
                        if orphan != nil { Image(systemName: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(Color.attention).help("Its parent has exited") }
                    }
                    if let note { Text(note.what).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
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
        .background(expanded ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .opacity(item.ended ? 0.45 : 1)
    }

    @ViewBuilder private var icon: some View {
        if let i = Icons.icon(for: p) { Image(nsImage: i).resizable() }
        else {
            Image(systemName: Icons.isSystem(p) ? "gearshape" : "terminal").foregroundStyle(.secondary)
        }
    }
}

private struct Detail: View {
    let p: Proc
    let group: RowItem?
    let note: Explanation?
    let orphan: Orphan?
    @State private var monitor = Monitor.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let note {
                Text(note.what).font(.caption).fixedSize(horizontal: false, vertical: true)
                Text(note.verdict.rawValue).font(.caption.weight(.medium)).foregroundStyle(note.verdict == .keep ? Color.attention : .secondary)
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
                if let g = group {
                    row("This process", "\(Fmt.cpu(p.cpu)) CPU · \(Fmt.bytes(p.memory))")
                    row("Whole group", "\(Fmt.cpu(g.cpu)) CPU · \(Fmt.bytes(g.memory)) · \(g.count) processes")
                }
                row("Usual CPU", usual)
                row("Running for", Fmt.ago(p.started))
                row("Parent", parent)
                row("PID", "\(p.pid)\(p.uid == 0 ? " · root" : p.uid != getuid() ? " · another user" : "")")
                if !p.path.isEmpty { row("Path", p.path) }
                if let a = monitor.args[p.pid], a.count > 1 { row("Arguments", a.dropFirst().joined(separator: " ")) }
            }
            .font(.caption)
            if p.uid == getuid() {
                HStack {
                    if monitor.canQuit(p) {
                        Button("Quit") { monitor.kill(p) }
                        Button("Force Quit") { monitor.kill(p, force: true) }
                    } else if p.isSessionCritical {
                        Text("Quitting this logs you out.").foregroundStyle(.secondary)
                    }
                    if let o = orphan, o.root.pid != p.pid { Button("Quit Whole Tree") { monitor.quit(o) } }
                    Spacer()
                    if !p.path.isEmpty {
                        Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p.path)]) } label: { Image(systemName: "folder") }
                            .help("Show in Finder")
                    }
                }
                .controlSize(.small)
            }
        }
    }

    private var usual: String {
        guard let b = monitor.baseline(p), b.minutes >= 30 else { return "not enough history yet" }
        let span = b.minutes < 60 ? "\(b.minutes) min" : "\(b.minutes / 60) h"
        return "\(Fmt.cpu(b.median)) typical, \(Fmt.cpu(b.p95)) at most (\(span) of activity)"
    }

    private var parent: String {
        if p.ppid == 1 { return orphan != nil ? "exited (now launchd)" : "launchd" }
        return monitor.processes.first { $0.pid == p.ppid }.map { "\($0.name) (\($0.pid))" } ?? "\(p.ppid)"
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(v).lineLimit(3).truncationMode(.middle).textSelection(.enabled)
        }
    }
}
