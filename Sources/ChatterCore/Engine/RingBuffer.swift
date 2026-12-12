import Foundation

/// High-performance O(1) fixed-capacity circular buffer with monotonic sequence tracking.
/// Designed for high-throughput chat streams (100-1000+ msg/sec) with zero array shifting.
public struct RingBuffer<Element>: RandomAccessCollection, Sendable where Element: Sendable {
    private var storage: [Element?]
    private var head: Int = 0
    private var _count: Int = 0
    public private(set) var totalAppended: UInt64 = 0
    public let capacity: Int

    public init(capacity: Int) {
        let safeCap = Swift.max(1, capacity)
        self.capacity = safeCap
        self.storage = Array(repeating: nil, count: safeCap)
    }

    public var startIndex: Int { 0 }
    public var endIndex: Int { _count }
    public var count: Int { _count }
    public var isEmpty: Bool { _count == 0 }

    /// Appends an element in O(1). Returns true if an old element was evicted.
    @discardableResult
    public mutating func append(_ element: Element) -> Bool {
        totalAppended &+= 1
        if _count < capacity {
            let idx = (head + _count) % capacity
            storage[idx] = element
            _count += 1
            return false
        } else {
            storage[head] = element
            head = (head + 1) % capacity
            return true
        }
    }

    /// Appends a batch of elements, returning `(evictedCount, addedCount)`.
    @discardableResult
    public mutating func append<S: Sequence>(contentsOf elements: S) -> (evicted: Int, added: Int) where S.Element == Element {
        var evicted = 0
        var added = 0
        for el in elements {
            if append(el) {
                evicted += 1
            }
            added += 1
        }
        return (evicted, added)
    }

    public subscript(position: Int) -> Element {
        get {
            precondition(position >= 0 && position < _count, "Index out of range")
            return storage[(head + position) % capacity]!
        }
        set {
            precondition(position >= 0 && position < _count, "Index out of range")
            storage[(head + position) % capacity] = newValue
        }
    }

    /// Mutates elements matching a predicate (e.g., marking messages deleted on CLEARCHAT/CLEARMSG).
    /// Returns the indices that were modified.
    @discardableResult
    public mutating func mutateMatching(_ predicate: (Element) -> Bool, transform: (inout Element) -> Void) -> [Int] {
        var modified: [Int] = []
        for i in 0..<_count {
            let physical = (head + i) % capacity
            if var el = storage[physical], predicate(el) {
                transform(&el)
                storage[physical] = el
                modified.append(i)
            }
        }
        return modified
    }

    /// Mutates elements where `transform` returns `true` (indicating an actual mutation), returning only modified indices.
    @discardableResult
    public mutating func mutateWhereChanged(_ transform: (inout Element) -> Bool) -> [Int] {
        var modified: [Int] = []
        for i in 0..<_count {
            let physical = (head + i) % capacity
            if var el = storage[physical], transform(&el) {
                storage[physical] = el
                modified.append(i)
            }
        }
        return modified
    }

    public mutating func removeAll() {
        storage = Array(repeating: nil, count: capacity)
        head = 0
        _count = 0
    }

    /// Returns a new RingBuffer with a different capacity, preserving the most recent elements.
    public func resized(to newCapacity: Int) -> RingBuffer<Element> {
        var next = RingBuffer<Element>(capacity: newCapacity)
        let keepCount = Swift.min(_count, next.capacity)
        let start = _count - keepCount
        for i in start..<_count {
            next.append(self[i])
        }
        next.totalAppended = self.totalAppended
        return next
    }
}
