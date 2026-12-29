import Foundation

/// Measured times of a spoken question. All values in seconds since you stopped talking.
struct LatencySample: Codable, Equatable {
    var date: Date
    var tier: String
    /// The app decided that you are done
    var sent: Double
    var firstText: Double?
    var firstSound: Double?
    /// The whole answer was there – the old version only began to speak now
    var fullText: Double?

    /// What the old version would have needed at best: fixed 1.5 s pause plus the complete answer
    var oldWay: Double? { fullText.map { $0 - sent + 1.5 } }
}

struct LatencyLog: Codable, Equatable {
    private(set) var samples: [LatencySample] = []
    private static let limit = 50

    mutating func add(_ sample: LatencySample) {
        samples.append(sample)
        if samples.count > Self.limit { samples.removeFirst(samples.count - Self.limit) }
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    var medianFirstSound: Double? { Self.median(samples.compactMap(\.firstSound)) }
    var medianOldWay: Double? { Self.median(samples.filter { $0.firstSound != nil }.compactMap(\.oldWay)) }
}

/// Estimated spending per calendar month, with a limit so there are no surprises
struct SpendLedger: Codable, Equatable {
    private(set) var month = ""
    private(set) var dollars = 0.0

    static func key(for date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: date)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)"
    }

    mutating func add(_ cost: Double, at date: Date) {
        let key = Self.key(for: date)
        if key != month {
            month = key
            dollars = 0
        }
        dollars += cost
    }

    func spent(in date: Date) -> Double { Self.key(for: date) == month ? dollars : 0 }
}
