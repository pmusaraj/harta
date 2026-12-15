import Foundation

struct MapRoute: Identifiable, Sendable {
    let id = UUID()
    let points: [Point]
    let steps: [Step]
    let seconds: Double
    let kilometers: Double
    let trafficDelaySeconds: Double?
    let usesLiveTraffic: Bool

    init(
        points: [Point],
        steps: [Step],
        seconds: Double,
        kilometers: Double,
        trafficDelaySeconds: Double? = nil,
        usesLiveTraffic: Bool = false
    ) {
        self.points = points
        self.steps = steps
        self.seconds = seconds
        self.kilometers = kilometers
        self.trafficDelaySeconds = trafficDelaySeconds
        self.usesLiveTraffic = usesLiveTraffic
    }

    var summary: String {
        "\(max(1, Int(ceil(seconds / 60)))) min · \(kilometers.formatted(.number.precision(.fractionLength(1)))) km"
    }

    var trafficDelayMinutes: Int? {
        guard usesLiveTraffic,
              let delay = trafficDelaySeconds,
              delay.isFinite,
              delay >= 60 else {
            return nil
        }
        let roundedMinutes = Int((delay / 60).rounded())
        return roundedMinutes >= 1 ? roundedMinutes : nil
    }

    var trafficDelaySummary: String? {
        trafficDelayMinutes.map { "+\($0) min traffic" }
    }
    struct Point: Equatable, Sendable { let latitude: Double; let longitude: Double }
    struct Step: Identifiable, Sendable {
        let id: Int
        let instruction: String
        let kilometers: Double
        let start: Int
        let end: Int
    }

    struct TrajectorySplit: Equatable, Sendable {
        let completed: [Point]
        let remaining: [Point]
        let segmentIndex: Int
        let segmentFraction: Double
    }

    /// Splits a polyline into completed and remaining portions at the user's closest forward projection along the route.
    static func splitTrajectory(
        points: [Point],
        at point: Point,
        minimumSegmentIndex: Int = 0,
        minimumSegmentFraction: Double = 0,
        localWindowMeters: Double = 500,
        localSnapThresholdMeters: Double = 50
    ) -> TrajectorySplit? {
        guard points.count >= 2, point.latitude.isFinite, point.longitude.isFinite else { return nil }

        let lastSegment = points.count - 2
        let startSegment = max(0, min(minimumSegmentIndex, lastSegment))
        let startFraction = max(0, min(1, minimumSegmentFraction))

        let metersPerDegreeLat = 111_320.0
        let metersPerDegreeLon = 111_320.0 * max(0.01, abs(cos(point.latitude * .pi / 180)))

        struct Projection {
            let segmentIndex: Int
            let t: Double
            let projected: Point
            let distanceSquared: Double
            let segmentLengthMeters: Double
        }

        func project(onto segmentIndex: Int) -> Projection? {
            let a = points[segmentIndex]
            let b = points[segmentIndex + 1]
            guard a.latitude.isFinite, a.longitude.isFinite,
                  b.latitude.isFinite, b.longitude.isFinite else { return nil }

            let ax = (a.longitude - point.longitude) * metersPerDegreeLon
            let ay = (a.latitude - point.latitude) * metersPerDegreeLat
            let bx = (b.longitude - point.longitude) * metersPerDegreeLon
            let by = (b.latitude - point.latitude) * metersPerDegreeLat
            let dx = bx - ax
            let dy = by - ay
            let lengthSquared = dx * dx + dy * dy
            let rawT = lengthSquared > 0 ? -(ax * dx + ay * dy) / lengthSquared : 0
            let minT = segmentIndex == startSegment ? startFraction : 0
            let t = max(minT, min(1, rawT))
            let px = ax + t * dx
            let py = ay + t * dy
            let projected = Point(
                latitude: a.latitude + t * (b.latitude - a.latitude),
                longitude: a.longitude + t * (b.longitude - a.longitude)
            )
            return Projection(
                segmentIndex: segmentIndex,
                t: t,
                projected: projected,
                distanceSquared: px * px + py * py,
                segmentLengthMeters: sqrt(lengthSquared)
            )
        }

        var localBest: Projection?
        var traversedMeters = 0.0
        for index in startSegment...lastSegment {
            if index > startSegment && traversedMeters > localWindowMeters { break }
            guard let candidate = project(onto: index) else { continue }
            if localBest == nil || candidate.distanceSquared < localBest!.distanceSquared {
                localBest = candidate
            }
            if index == startSegment {
                traversedMeters += candidate.segmentLengthMeters * (1 - candidate.t)
            } else {
                traversedMeters += candidate.segmentLengthMeters
            }
        }

        let best: Projection?
        if let localBest, localBest.distanceSquared <= localSnapThresholdMeters * localSnapThresholdMeters {
            best = localBest
        } else {
            var globalBest = localBest
            for index in startSegment...lastSegment {
                guard let candidate = project(onto: index) else { continue }
                if globalBest == nil || candidate.distanceSquared < globalBest!.distanceSquared {
                    globalBest = candidate
                }
            }
            best = globalBest
        }

        guard let best else { return nil }

        let completedRaw: [Point]
        let remainingRaw: [Point]
        if best.t <= 1e-6 {
            completedRaw = Array(points[0...best.segmentIndex])
            remainingRaw = Array(points[best.segmentIndex...])
        } else if best.t >= 1 - 1e-6 {
            completedRaw = Array(points[0...(best.segmentIndex + 1)])
            remainingRaw = Array(points[(best.segmentIndex + 1)...])
        } else {
            var completedPrefix = Array(points[0...best.segmentIndex])
            if best.projected != points[best.segmentIndex] {
                completedPrefix.append(best.projected)
            }
            completedRaw = completedPrefix

            var remainingSuffix: [Point] = []
            if best.projected != points[best.segmentIndex + 1] {
                remainingSuffix.append(best.projected)
            }
            remainingSuffix.append(contentsOf: points[(best.segmentIndex + 1)...])
            remainingRaw = remainingSuffix
        }

        let completed = completedRaw.count >= 2 ? completedRaw : []
        let remaining = remainingRaw.count >= 2 ? remainingRaw : []
        return TrajectorySplit(
            completed: completed,
            remaining: remaining,
            segmentIndex: best.segmentIndex,
            segmentFraction: best.t
        )
    }
}
