import Foundation

enum SeriesDownsampler {
    static func minMaxTimeSeries(_ points: [(Date, Double)], maxPoints: Int) -> [(Date, Double)] {
        guard points.count > maxPoints, maxPoints > 0 else { return points }
        let sorted = points.sorted { $0.0 < $1.0 }
        let bucketSize = Double(sorted.count) / Double(maxPoints)

        var result: [(Date, Double)] = []
        result.reserveCapacity(maxPoints * 2)

        for bucket in 0..<maxPoints {
            let start = Int(Double(bucket) * bucketSize)
            let end = min(sorted.count, Int(Double(bucket + 1) * bucketSize))
            guard start < end else { continue }
            let slice = sorted[start..<end]

            if let minPoint = slice.min(by: { $0.1 < $1.1 }) {
                result.append(minPoint)
            }
            if let maxPoint = slice.max(by: { $0.1 < $1.1 }) {
                result.append(maxPoint)
            }
        }

        if let first = sorted.first {
            result.append(first)
        }
        if let last = sorted.last {
            result.append(last)
        }

        var unique: [(Date, Double)] = []
        unique.reserveCapacity(result.count)
        var seen = Set<Date>()
        for point in result.sorted(by: { $0.0 < $1.0 }) {
            if seen.insert(point.0).inserted {
                unique.append(point)
            }
        }
        return unique
    }
}
