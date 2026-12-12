import XCTest
@testable import ChatterCore

final class RingBufferTests: XCTestCase {
    func testWrapAroundAndEviction() {
        var buf = RingBuffer<Int>(capacity: 4)
        XCTAssertTrue(buf.isEmpty)
        for i in 1...6 {
            buf.append(i)
        }
        XCTAssertEqual(buf.count, 4)
        XCTAssertEqual(buf.totalAppended, 6)
        XCTAssertEqual(Array(buf), [3, 4, 5, 6])
    }

    func testMutateMatching() {
        var buf = RingBuffer<String>(capacity: 5)
        buf.append(contentsOf: ["a", "b", "a", "c"])
        let changed = buf.mutateMatching({ $0 == "a" }) { $0 = "A" }
        XCTAssertEqual(changed, [0, 2])
        XCTAssertEqual(Array(buf), ["A", "b", "A", "c"])
    }

    func testResizePreservesMostRecent() {
        var buf = RingBuffer<Int>(capacity: 6)
        buf.append(contentsOf: [1, 2, 3, 4, 5, 6])
        let smaller = buf.resized(to: 3)
        XCTAssertEqual(Array(smaller), [4, 5, 6])
        XCTAssertEqual(smaller.totalAppended, 6)
    }
}
