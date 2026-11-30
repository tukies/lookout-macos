import Foundation

/// Processes arranged under their parents, each node carrying the totals of its whole
/// subtree. launchd (pid 1) and the kernel (pid 0) parent almost everything, so their
/// children become top-level groups instead of nesting under them.
public struct ProcessForest: Sendable {
    public struct Node: Sendable {
        public let proc: Proc
        public var children: [Int32]
        /// Itself plus every descendant.
        public var cpu: Double
        public var memory: UInt64
        public var count: Int
    }

    public private(set) var nodes: [Int32: Node] = [:]
    public private(set) var roots: [Int32] = []

    public init(_ procs: [Proc]) {
        for p in procs { nodes[p.pid] = Node(proc: p, children: [], cpu: p.cpu, memory: p.memory, count: 1) }
        for p in procs {
            if p.ppid > 1, p.ppid != p.pid, nodes[p.ppid] != nil { nodes[p.ppid]!.children.append(p.pid) }
            else { roots.append(p.pid) }
        }
        // Totals, bottom up. `visiting` guards against a cycle from a reused pid.
        var done = Set<Int32>(), visiting = Set<Int32>()
        func total(_ pid: Int32) {
            guard !done.contains(pid), !visiting.contains(pid), var n = nodes[pid] else { return }
            visiting.insert(pid)
            var kept: [Int32] = []
            for c in n.children where !visiting.contains(c) {
                total(c)
                if let cn = nodes[c] { n.cpu += cn.cpu; n.memory += cn.memory; n.count += cn.count }
                kept.append(c)
            }
            // A child that is also an ancestor is a cycle: cut it, so walking the tree ends.
            n.children = kept
            nodes[pid] = n
            visiting.remove(pid)
            done.insert(pid)
        }
        for r in roots { total(r) }
        // Anything only reachable through a cycle becomes a root of its own.
        for pid in nodes.keys.sorted() where !done.contains(pid) {
            // Climb to a process on the cycle itself: one hanging below the cycle must stay
            // a child, or it would be listed twice.
            var top = pid, seen: Set<Int32> = [pid]
            while let parent = nodes[top]?.proc.ppid, nodes[parent] != nil, seen.insert(parent).inserted { top = parent }
            roots.append(top)
            total(top)
        }
    }

    public subscript(pid: Int32) -> Node? { nodes[pid] }
}
