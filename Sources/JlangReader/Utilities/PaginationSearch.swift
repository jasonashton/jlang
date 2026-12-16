import Foundation

/// Partitions a sequence of `0..<count` items into contiguous page ranges using galloping + binary search.
///
/// Each page always contains at least one item (`start..<(start + 1)`), and grows to the largest
/// upper bound `end <= count` for which `fits(start..<end)` returns `true`.
public enum PaginationSearch {
    /// Returns the exclusive upper bound of the largest page starting at `start` that fits.
    public static func pageEnd(from start: Int, count: Int, fits: (Range<Int>) -> Bool) -> Int {
        guard start >= 0, start < count else { return max(0, min(start, count)) }
        var low = start + 1
        var step = 1
        var failedBound = false
        while low + step <= count {
            if fits(start..<(low + step)) {
                low += step
                step *= 2
            } else {
                failedBound = true
                break
            }
        }
        var high = failedBound ? min(count, low + step - 1) : count
        while low < high {
            let mid = low + (high - low + 1) / 2
            if fits(start..<mid) {
                low = mid
            } else {
                high = mid - 1
            }
        }
        return low
    }

    /// Partitions `0..<count` into contiguous page ranges.
    public static func paginate(count: Int, fits: (Range<Int>) -> Bool) -> [Range<Int>] {
        guard count > 0 else { return [] }
        var pages: [Range<Int>] = []
        var start = 0
        while start < count {
            let end = pageEnd(from: start, count: count, fits: fits)
            pages.append(start..<end)
            start = end
        }
        return pages
    }
}
