struct Bounds {
    var lower: Vector3
    var upper: Vector3

    static let empty = Bounds(lower: Vector3(repeating: .infinity), upper: Vector3(repeating: -.infinity))

    mutating func add(_ point: Vector3) {
        lower = minimum(lower, point)
        upper = maximum(upper, point)
    }

    mutating func add(_ other: Bounds) {
        lower = minimum(lower, other.lower)
        upper = maximum(upper, other.upper)
    }

    var halfArea: Float {
        let d = upper - lower
        return d.x * d.y + d.y * d.z + d.z * d.x
    }
}

/// Builds a binary BVH by evaluating the surface area heuristic at every possible split.
///
/// The exact sweep is O(n log² n), which takes milliseconds for the thousands of primitives this
/// renderer targets.
public enum BVHBuilder {
    static let maximumLeafSize = 4
    /// Splits below this depth are balanced, which bounds the traversal stack at 64 entries.
    static let maximumSweepDepth = 32

    /// Returns the nodes, root first, and the order in which the leaves reference the primitives.
    public static func build(_ primitives: [Primitive]) -> (nodes: [BVHNode], order: [Int]) {
        precondition(!primitives.isEmpty, "a BVH needs at least one primitive")
        let bounds = primitives.map(\.bounds)
        let centers = bounds.map { ($0.lower + $0.upper) * 0.5 }
        var order = Array(primitives.indices)
        var nodes = [BVHNode(.empty, first: 0, count: 0)]
        var pending = [(node: 0, range: order.indices, depth: 0)]

        while let (node, range, depth) = pending.popLast() {
            var total = Bounds.empty
            for i in order[range] { total.add(bounds[i]) }

            let split = bestSplit(order[range], bounds: bounds, centers: centers, balanced: depth >= maximumSweepDepth)
            // Costs in units of one primitive test, with a node visit counted as one too.
            let isLeaf = split.map { range.count <= maximumLeafSize && $0.cost / total.halfArea + 1 >= Float(range.count) } ?? true
            guard let split, !isLeaf else {
                nodes[node] = BVHNode(total, first: UInt32(range.lowerBound), count: UInt32(range.count))
                continue
            }
            order.replaceSubrange(range, with: split.order)
            let middle = range.lowerBound + split.leftCount
            let left = nodes.count
            nodes[node] = BVHNode(total, first: UInt32(left), count: 0)
            nodes.append(nodes[node])
            nodes.append(nodes[node])
            pending.append((left + 1, middle..<range.upperBound, depth + 1))
            pending.append((left, range.lowerBound..<middle, depth + 1))
        }
        return (nodes, order)
    }

    private struct Split {
        var order: [Int]
        var leftCount: Int
        /// Sum over both sides of half the surface area times the number of primitives.
        var cost: Float
    }

    private static func bestSplit(_ items: ArraySlice<Int>, bounds: [Bounds], centers: [Vector3], balanced: Bool) -> Split? {
        guard items.count > 1 else { return nil }
        var best: Split?
        for axis in 0..<3 {
            let sorted = items.sorted { (centers[$0][axis], $0) < (centers[$1][axis], $1) }
            var rightAreas = [Float](repeating: 0, count: sorted.count)
            var right = Bounds.empty
            for i in stride(from: sorted.count - 1, to: 0, by: -1) {
                right.add(bounds[sorted[i]])
                rightAreas[i] = right.halfArea
            }
            var left = Bounds.empty
            for i in 1..<sorted.count {
                left.add(bounds[sorted[i - 1]])
                if balanced, i != sorted.count / 2 { continue }
                let cost = left.halfArea * Float(i) + rightAreas[i] * Float(sorted.count - i)
                if best == nil || cost < best!.cost { best = Split(order: sorted, leftCount: i, cost: cost) }
            }
        }
        return best
    }
}
