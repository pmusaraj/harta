import CoreLocation
import FerrostarCoreFFI
import Foundation

/// Decodes TomTom Routing API v1 responses into Harta `MapRoute` previews and Ferrostar `Route`s.
struct TomTomRouteResponse: Decodable, Sendable {
    let routes: [RouteData]

    struct RouteData: Decodable, Sendable {
        let summary: Summary
        let legs: [Leg]
        let guidance: Guidance?
    }

    struct Summary: Decodable, Sendable {
        let lengthInMeters: Double
        let travelTimeInSeconds: Double
        let trafficDelayInSeconds: Double?
    }

    struct Leg: Decodable, Sendable {
        let points: [Coordinate]
    }

    struct Coordinate: Decodable, Sendable {
        let latitude: Double
        let longitude: Double
    }

    struct Guidance: Decodable, Sendable {
        let instructions: [Instruction]?
    }

    struct Instruction: Decodable, Sendable {
        let routeOffsetInMeters: Double?
        let travelTimeInSeconds: Double?
        let point: Coordinate?
        let pointIndex: Int?
        let maneuver: String?
        let message: String?
        let combinedMessage: String?
        let street: String?
        let roadNumbers: [String]?
        let signpostText: String?
        let exitNumber: String?
        let roundaboutExitNumber: Int?
        let drivingSide: String?
        let instructionType: String?
        let possibleCombineWithNext: Bool?
    }

    func mapRoute() throws -> MapRoute {
        guard let first = routes.first else {
            throw URLError(.cannotParseResponse)
        }
        return try first.mapRoute()
    }

    func ferrostarRoutes(origin: GeographicCoordinate, destinationWaypoints: [Waypoint]) throws -> [FerrostarCoreFFI.Route] {
        guard !routes.isEmpty else {
            throw URLError(.cannotParseResponse)
        }
        return try routes.map {
            try $0.ferrostarRoute(origin: origin, destinationWaypoints: destinationWaypoints)
        }
    }
}

extension TomTomRouteResponse.RouteData {
    func validatedPoints() throws -> [TomTomRouteResponse.Coordinate] {
        guard summary.travelTimeInSeconds.isFinite,
              summary.travelTimeInSeconds >= 0,
              Int(exactly: ceil(summary.travelTimeInSeconds / 60)) != nil,
              summary.lengthInMeters.isFinite,
              summary.lengthInMeters >= 0,
              Int(exactly: summary.lengthInMeters.rounded()) != nil else {
            throw URLError(.cannotParseResponse)
        }
        let points = legs.flatMap(\.points)
        guard points.count >= 2 else {
            throw URLError(.cannotParseResponse)
        }
        for point in points {
            guard point.latitude.isFinite,
                  point.longitude.isFinite,
                  (-90...90).contains(point.latitude),
                  (-180...180).contains(point.longitude) else {
                throw URLError(.cannotParseResponse)
            }
        }
        return points
    }

    func mapRoute() throws -> MapRoute {
        let coords = try validatedPoints()
        let mapPoints = coords.map { MapRoute.Point(latitude: $0.latitude, longitude: $0.longitude) }
        let instructions = guidance?.instructions ?? []
        let pointIndices = Self.resolvePointIndices(for: instructions, in: coords, pinFirstAndLast: false)

        for instruction in instructions {
            if let offset = instruction.routeOffsetInMeters {
                guard offset.isFinite, offset >= 0 else {
                    throw URLError(.cannotParseResponse)
                }
            }
        }

        var steps: [MapRoute.Step] = []
        steps.reserveCapacity(instructions.count)
        for index in instructions.indices {
            let cur = instructions[index]
            let start = pointIndices[index]
            let end: Int
            let rawStepMeters: Double

            if index + 1 < instructions.count {
                let next = instructions[index + 1]
                end = pointIndices[index + 1]
                if let curOffset = cur.routeOffsetInMeters, let nextOffset = next.routeOffsetInMeters {
                    let delta = nextOffset - curOffset
                    guard delta >= 0 else {
                        throw URLError(.cannotParseResponse)
                    }
                    rawStepMeters = delta
                } else {
                    rawStepMeters = Self.haversineLength(coords[start...end])
                }
            } else {
                end = coords.count - 1
                if Self.isArrivalManeuver(cur.maneuver), start == end {
                    rawStepMeters = 0
                } else if let curOffset = cur.routeOffsetInMeters {
                    rawStepMeters = max(0, summary.lengthInMeters - curOffset)
                } else {
                    rawStepMeters = Self.haversineLength(coords[start...end])
                }
            }

            guard rawStepMeters.isFinite,
                  rawStepMeters >= 0,
                  Int(exactly: rawStepMeters.rounded()) != nil else {
                throw URLError(.cannotParseResponse)
            }

            let text = Self.nonEmpty(cur.message)
                ?? Self.nonEmpty(cur.street)
                ?? "Follow the route"
            steps.append(
                MapRoute.Step(
                    id: index,
                    instruction: text,
                    kilometers: rawStepMeters / 1_000,
                    start: start,
                    end: end
                )
            )
        }

        let trafficDelay: Double?
        let usesLiveTraffic: Bool
        if let rawDelay = summary.trafficDelayInSeconds, rawDelay.isFinite, rawDelay >= 0 {
            trafficDelay = rawDelay
            usesLiveTraffic = true
        } else {
            trafficDelay = nil
            usesLiveTraffic = false
        }

        return MapRoute(
            points: mapPoints,
            steps: steps,
            seconds: summary.travelTimeInSeconds,
            kilometers: summary.lengthInMeters / 1_000,
            trafficDelaySeconds: trafficDelay,
            usesLiveTraffic: usesLiveTraffic
        )
    }

    func ferrostarRoute(
        origin: GeographicCoordinate,
        destinationWaypoints: [Waypoint]
    ) throws -> FerrostarCoreFFI.Route {
        let coords = try validatedPoints()
        let geometry = coords.map { GeographicCoordinate(lat: $0.latitude, lng: $0.longitude) }
        let bbox = Self.boundingBox(for: geometry)

        let originWaypoint = Waypoint(coordinate: geometry.first ?? origin, kind: .break)
        let trailingWaypoints = destinationWaypoints.isEmpty
            ? [Waypoint(coordinate: geometry.last ?? origin, kind: .break)]
            : destinationWaypoints
        let waypoints = [originWaypoint] + trailingWaypoints

        let rawInstructions = guidance?.instructions ?? []
        for instruction in rawInstructions {
            if let offset = instruction.routeOffsetInMeters {
                guard offset.isFinite, offset >= 0 else {
                    throw URLError(.cannotParseResponse)
                }
            }
            if let time = instruction.travelTimeInSeconds {
                guard time.isFinite, time >= 0 else {
                    throw URLError(.cannotParseResponse)
                }
            }
        }

        let normalizedInstructions = Self.normalizedInstructions(
            rawInstructions,
            totalMeters: summary.lengthInMeters,
            totalSeconds: summary.travelTimeInSeconds,
            endCoordinate: coords.last
        )
        let steps = Self.buildFerrostarSteps(
            from: normalizedInstructions,
            coords: coords,
            geometry: geometry,
            totalMeters: summary.lengthInMeters,
            totalSeconds: summary.travelTimeInSeconds
        )

        return FerrostarCoreFFI.Route(
            geometry: geometry,
            bbox: bbox,
            distance: summary.lengthInMeters,
            waypoints: waypoints,
            steps: steps
        )
    }

    // MARK: - Helpers

    private static func normalizedInstructions(
        _ raw: [TomTomRouteResponse.Instruction],
        totalMeters: Double,
        totalSeconds: Double,
        endCoordinate: TomTomRouteResponse.Coordinate?
    ) -> [TomTomRouteResponse.Instruction] {
        guard !raw.isEmpty else {
            return [
                syntheticInstruction(
                    offsetMeters: 0,
                    travelTimeSeconds: 0,
                    maneuver: "DEPART",
                    message: "Follow the route"
                ),
                syntheticInstruction(
                    offsetMeters: totalMeters,
                    travelTimeSeconds: totalSeconds,
                    maneuver: "ARRIVE",
                    message: "You have arrived at your destination"
                )
            ]
        }

        if raw.count == 1 {
            let only = raw[0]
            let depart = isArrivalManeuver(only.maneuver)
                ? syntheticInstruction(
                    offsetMeters: 0,
                    travelTimeSeconds: 0,
                    maneuver: "DEPART",
                    message: "Follow the route"
                )
                : only
            let arrive = isArrivalManeuver(only.maneuver)
                ? only
                : syntheticInstruction(
                    offsetMeters: totalMeters,
                    travelTimeSeconds: totalSeconds,
                    coordinate: endCoordinate,
                    maneuver: "ARRIVE",
                    message: "You have arrived at your destination"
                )
            return [depart, arrive]
        }

        var list = raw
        if let last = list.last, !isArrivalManeuver(last.maneuver) {
            list.append(
                syntheticInstruction(
                    offsetMeters: totalMeters,
                    travelTimeSeconds: totalSeconds,
                    coordinate: endCoordinate,
                    maneuver: "ARRIVE",
                    message: "You have arrived at your destination"
                )
            )
        }
        return list
    }

    private static func syntheticInstruction(
        offsetMeters: Double,
        travelTimeSeconds: Double,
        coordinate: TomTomRouteResponse.Coordinate? = nil,
        pointIndex: Int? = nil,
        maneuver: String,
        message: String
    ) -> TomTomRouteResponse.Instruction {
        TomTomRouteResponse.Instruction(
            routeOffsetInMeters: offsetMeters,
            travelTimeInSeconds: travelTimeSeconds,
            point: coordinate,
            pointIndex: pointIndex,
            maneuver: maneuver,
            message: message,
            combinedMessage: nil,
            street: nil,
            roadNumbers: nil,
            signpostText: nil,
            exitNumber: nil,
            roundaboutExitNumber: nil,
            drivingSide: nil,
            instructionType: nil,
            possibleCombineWithNext: nil
        )
    }

    private static func buildFerrostarSteps(
        from instructions: [TomTomRouteResponse.Instruction],
        coords: [TomTomRouteResponse.Coordinate],
        geometry: [GeographicCoordinate],
        totalMeters: Double,
        totalSeconds: Double
    ) -> [RouteStep] {
        let pointIndices = resolvePointIndices(for: instructions, in: coords, pinFirstAndLast: true)
        let travelCount = instructions.count - 1

        var stepDistances: [Double] = []
        stepDistances.reserveCapacity(travelCount)
        var stepGeometries: [[GeographicCoordinate]] = []
        stepGeometries.reserveCapacity(travelCount)
        var geometryLengths: [Double] = []
        geometryLengths.reserveCapacity(travelCount)

        for i in 0..<travelCount {
            let startIdx = pointIndices[i]
            let endIdx = pointIndices[i + 1]
            let sliced = Array(geometry[startIdx...endIdx])
            let stepGeometry = sliced.count >= 2 ? sliced : [geometry[startIdx], geometry[endIdx]]
            let geomLength = haversineLength(coords[startIdx...endIdx])

            let offsetDelta: Double?
            if let curOffset = instructions[i].routeOffsetInMeters,
               let nextOffset = instructions[i + 1].routeOffsetInMeters,
               nextOffset >= curOffset {
                offsetDelta = nextOffset - curOffset
            } else {
                offsetDelta = nil
            }

            let stepDistance: Double
            if let delta = offsetDelta, delta > 0 || geomLength == 0 {
                stepDistance = delta
            } else {
                stepDistance = geomLength
            }

            stepGeometries.append(stepGeometry)
            geometryLengths.append(geomLength)
            stepDistances.append(stepDistance)
        }

        let stepDurations = computeStepDurations(
            instructions: instructions,
            stepDistances: stepDistances,
            totalMeters: totalMeters,
            totalSeconds: totalSeconds
        )

        var steps: [RouteStep] = []
        steps.reserveCapacity(instructions.count)

        for i in 0..<travelCount {
            let cur = instructions[i]
            let next = instructions[i + 1]
            let stepGeometry = stepGeometries[i]
            let stepDistance = stepDistances[i]
            let stepDuration = stepDurations[i]
            let effectiveLength = max(stepDistance, geometryLengths[i])

            let nextManeuver = mapManeuver(next.maneuver)
            let nextExits = exitNumbers(for: next)
            let primaryText = visualPrimaryText(for: next, maneuverType: nextManeuver.type)

            let secondaryContent: VisualInstructionContent?
            if let signpost = nonEmpty(next.signpostText), signpost != primaryText {
                secondaryContent = VisualInstructionContent(
                    text: signpost,
                    maneuverType: nil,
                    maneuverModifier: nil,
                    roundaboutExitDegrees: nil,
                    laneInfo: nil,
                    exitNumbers: []
                )
            } else {
                secondaryContent = nil
            }

            let visualInstruction = VisualInstruction(
                primaryContent: VisualInstructionContent(
                    text: primaryText,
                    maneuverType: nextManeuver.type,
                    maneuverModifier: nextManeuver.modifier,
                    roundaboutExitDegrees: nil,
                    laneInfo: nil,
                    exitNumbers: nextExits
                ),
                secondaryContent: secondaryContent,
                subContent: nil,
                // Ferrostar shows visual instructions where distanceToEnd - trigger <= 5.0;
                // adding +10 ensures immediate display when entering the step even if haversine differs slightly.
                triggerDistanceBeforeManeuver: effectiveLength + 10
            )

            var spokenInstructions: [SpokenInstruction] = []
            if i == 0, effectiveLength > 180, let departMessage = nonEmpty(cur.message) {
                spokenInstructions.append(
                    SpokenInstruction(
                        text: departMessage,
                        ssml: nil,
                        triggerDistanceBeforeManeuver: effectiveLength + 10,
                        utteranceId: UUID()
                    )
                )
            }
            if let upcomingSpeech = nonEmpty(next.combinedMessage) ?? nonEmpty(next.message) {
                let triggerDistance: Double = (i == 0 && effectiveLength > 180)
                    ? min(effectiveLength * 0.5, 300)
                    : min(effectiveLength + 10, 300)
                spokenInstructions.append(
                    SpokenInstruction(
                        text: upcomingSpeech,
                        ssml: nil,
                        triggerDistanceBeforeManeuver: triggerDistance,
                        utteranceId: UUID()
                    )
                )
            }

            let roadName = nonEmpty(cur.street) ?? cur.roadNumbers?.compactMap(nonEmpty).first
            let stepInstruction = nonEmpty(cur.message) ?? roadName ?? "Follow the route"
            let roundaboutExit: UInt8? = cur.roundaboutExitNumber.flatMap {
                (1...255).contains($0) ? UInt8($0) : nil
            }

            steps.append(
                RouteStep(
                    geometry: stepGeometry,
                    distance: stepDistance,
                    duration: stepDuration,
                    roadName: roadName,
                    exits: exitNumbers(for: cur),
                    instruction: stepInstruction,
                    visualInstructions: [visualInstruction],
                    spokenInstructions: spokenInstructions,
                    annotations: nil,
                    incidents: [],
                    drivingSide: mapDrivingSide(cur.drivingSide),
                    roundaboutExitNumber: roundaboutExit
                )
            )
        }

        let last = instructions[instructions.count - 1]
        let endCoord = geometry[geometry.count - 1]
        let arriveText = nonEmpty(last.message) ?? "You have arrived at your destination"
        let arriveMapped = mapManeuver(last.maneuver)
        let arriveModifier = arriveMapped.modifier
        let arriveVisual = VisualInstruction(
            primaryContent: VisualInstructionContent(
                text: arriveText,
                maneuverType: .arrive,
                maneuverModifier: arriveModifier,
                roundaboutExitDegrees: nil,
                laneInfo: nil,
                exitNumbers: exitNumbers(for: last)
            ),
            secondaryContent: nil,
            subContent: nil,
            triggerDistanceBeforeManeuver: 0
        )
        let arriveSpoken = SpokenInstruction(
            text: arriveText,
            ssml: nil,
            triggerDistanceBeforeManeuver: 0,
            utteranceId: UUID()
        )
        steps.append(
            RouteStep(
                geometry: [endCoord, endCoord],
                distance: 0,
                duration: 0,
                roadName: nonEmpty(last.street),
                exits: exitNumbers(for: last),
                instruction: arriveText,
                visualInstructions: [arriveVisual],
                spokenInstructions: [arriveSpoken],
                annotations: nil,
                incidents: [],
                drivingSide: mapDrivingSide(last.drivingSide),
                roundaboutExitNumber: nil
            )
        )

        return steps
    }

    private static func computeStepDurations(
        instructions: [TomTomRouteResponse.Instruction],
        stepDistances: [Double],
        totalMeters: Double,
        totalSeconds: Double
    ) -> [Double] {
        let travelCount = instructions.count - 1
        guard travelCount > 0 else { return [] }

        let cumulativeTimes = instructions.map(\.travelTimeInSeconds)
        if cumulativeTimes.allSatisfy({ $0 != nil }) {
            let times = cumulativeTimes.compactMap { $0 }
            var deltas: [Double] = []
            deltas.reserveCapacity(travelCount)
            var isMonotonic = true
            for i in 0..<travelCount {
                let delta = times[i + 1] - times[i]
                if delta < 0 || !delta.isFinite {
                    isMonotonic = false
                    break
                }
                deltas.append(delta)
            }
            if isMonotonic, (deltas.reduce(0, +) > 0 || totalSeconds == 0) {
                let sum = deltas.reduce(0, +)
                if sum < totalSeconds, let last = deltas.indices.last {
                    // Preserve total summary duration when cumulative timestamps stop short of destination.
                    deltas[last] += totalSeconds - sum
                }
                return deltas
            }
        }

        let distanceSum = stepDistances.reduce(0, +)
        let denominator = distanceSum > 0 ? distanceSum : totalMeters
        if denominator > 0 {
            return stepDistances.map { totalSeconds * ($0 / denominator) }
        }
        let even = totalSeconds / Double(travelCount)
        return Array(repeating: even, count: travelCount)
    }

    private static func visualPrimaryText(
        for instruction: TomTomRouteResponse.Instruction,
        maneuverType: ManeuverType
    ) -> String {
        switch maneuverType {
        case .arrive, .roundabout, .rotary, .roundaboutTurn, .exitRoundabout, .exitRotary, .offRamp:
            return nonEmpty(instruction.message)
                ?? nonEmpty(instruction.street)
                ?? instruction.roadNumbers?.compactMap(nonEmpty).first
                ?? nonEmpty(instruction.signpostText)
                ?? "Follow the route"
        default:
            if instruction.maneuver?.uppercased().contains("UTURN") == true {
                return nonEmpty(instruction.message)
                    ?? nonEmpty(instruction.street)
                    ?? "Make a U-turn"
            }
            return nonEmpty(instruction.street)
                ?? instruction.roadNumbers?.compactMap(nonEmpty).first
                ?? nonEmpty(instruction.signpostText)
                ?? nonEmpty(instruction.message)
                ?? "Follow the route"
        }
    }

    private static func exitNumbers(for instruction: TomTomRouteResponse.Instruction) -> [String] {
        var result: [String] = []
        if let exit = nonEmpty(instruction.exitNumber) {
            result.append(exit)
        }
        if let roads = instruction.roadNumbers {
            for road in roads {
                if let trimmed = nonEmpty(road), !result.contains(trimmed) {
                    result.append(trimmed)
                }
            }
        }
        return result
    }

    static func resolvePointIndices(
        for instructions: [TomTomRouteResponse.Instruction],
        in points: [TomTomRouteResponse.Coordinate],
        pinFirstAndLast: Bool
    ) -> [Int] {
        guard !instructions.isEmpty, !points.isEmpty else { return [] }
        var result: [Int] = []
        result.reserveCapacity(instructions.count)
        var prevIndex = 0
        let maxIndex = points.count - 1

        for (index, instruction) in instructions.enumerated() {
            let candidate: Int
            if pinFirstAndLast && index == 0 {
                candidate = 0
            } else if pinFirstAndLast && index == instructions.count - 1 {
                candidate = maxIndex
            } else if let pi = instruction.pointIndex, pi >= 0 {
                candidate = min(max(pi, prevIndex), maxIndex)
            } else if let coord = instruction.point, coord.latitude.isFinite, coord.longitude.isFinite {
                candidate = closestPointIndex(in: points, from: prevIndex, to: coord)
            } else {
                candidate = prevIndex
            }
            let clamped = min(max(candidate, prevIndex), maxIndex)
            result.append(clamped)
            prevIndex = clamped
        }
        return result
    }

    private static func closestPointIndex(
        in points: [TomTomRouteResponse.Coordinate],
        from startIndex: Int,
        to target: TomTomRouteResponse.Coordinate
    ) -> Int {
        let targetLoc = CLLocation(latitude: target.latitude, longitude: target.longitude)
        var bestIndex = startIndex
        var bestDistance = Double.greatestFiniteMagnitude
        for i in startIndex..<points.count {
            let pt = points[i]
            let dist = targetLoc.distance(from: CLLocation(latitude: pt.latitude, longitude: pt.longitude))
            if dist < bestDistance {
                bestDistance = dist
                bestIndex = i
            }
        }
        return bestIndex
    }

    private static func boundingBox(for geometry: [GeographicCoordinate]) -> BoundingBox {
        var minLat = Double.greatestFiniteMagnitude
        var maxLat = -Double.greatestFiniteMagnitude
        var minLon = Double.greatestFiniteMagnitude
        var maxLon = -Double.greatestFiniteMagnitude
        for coord in geometry {
            minLat = min(minLat, coord.lat)
            maxLat = max(maxLat, coord.lat)
            minLon = min(minLon, coord.lng)
            maxLon = max(maxLon, coord.lng)
        }
        return BoundingBox(
            sw: GeographicCoordinate(lat: minLat, lng: minLon),
            ne: GeographicCoordinate(lat: maxLat, lng: maxLon)
        )
    }

    private static func haversineLength(_ coords: ArraySlice<TomTomRouteResponse.Coordinate>) -> Double {
        guard coords.count >= 2 else { return 0 }
        var total = 0.0
        var prev: CLLocation?
        for coord in coords {
            let cur = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
            if let prev {
                total += cur.distance(from: prev)
            }
            prev = cur
        }
        return total
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func isArrivalManeuver(_ raw: String?) -> Bool {
        guard let code = raw?.uppercased() else { return false }
        return code.hasPrefix("ARRIVE")
    }

    static func mapDrivingSide(_ raw: String?) -> DrivingSide? {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "LEFT":
            return .left
        case "RIGHT":
            return .right
        default:
            return nil
        }
    }

    static func mapManeuver(_ raw: String?) -> (type: ManeuverType, modifier: ManeuverModifier) {
        let code = raw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        switch code {
        case "DEPART":
            return (.depart, .straight)
        case "ARRIVE", "ARRIVE_AHEAD", "WAYPOINT_REACHED":
            return (.arrive, .straight)
        case "ARRIVE_LEFT", "WAYPOINT_LEFT":
            return (.arrive, .left)
        case "ARRIVE_RIGHT", "WAYPOINT_RIGHT":
            return (.arrive, .right)
        case "TURN_LEFT":
            return (.turn, .left)
        case "TURN_RIGHT":
            return (.turn, .right)
        case "SHARP_LEFT":
            return (.turn, .sharpLeft)
        case "SHARP_RIGHT":
            return (.turn, .sharpRight)
        case "BEAR_LEFT", "SLIGHT_LEFT":
            return (.turn, .slightLeft)
        case "BEAR_RIGHT", "SLIGHT_RIGHT":
            return (.turn, .slightRight)
        case "KEEP_LEFT":
            return (.fork, .slightLeft)
        case "KEEP_RIGHT":
            return (.fork, .slightRight)
        case "STRAIGHT", "FOLLOW":
            return (.continue, .straight)
        case "MAKE_UTURN", "TRY_MAKE_UTURN":
            return (.turn, .uTurn)
        case "ENTER_MOTORWAY", "ENTER_FREEWAY", "ENTER_HIGHWAY":
            return (.onRamp, .straight)
        case "MOTORWAY_EXIT_LEFT", "EXIT_MOTORWAY_LEFT", "SWITCH_MOTORWAY_LEFT", "TAKE_EXIT_LEFT":
            return (.offRamp, .slightLeft)
        case "MOTORWAY_EXIT_RIGHT", "EXIT_MOTORWAY_RIGHT", "SWITCH_MOTORWAY_RIGHT", "TAKE_EXIT_RIGHT", "TAKE_EXIT":
            return (.offRamp, .slightRight)
        case "ROUNDABOUT_LEFT":
            return (.roundabout, .left)
        case "ROUNDABOUT_RIGHT":
            return (.roundabout, .right)
        case "ROUNDABOUT_SHARP_LEFT":
            return (.roundabout, .sharpLeft)
        case "ROUNDABOUT_SHARP_RIGHT":
            return (.roundabout, .sharpRight)
        case "ROUNDABOUT_SLIGHT_LEFT":
            return (.roundabout, .slightLeft)
        case "ROUNDABOUT_SLIGHT_RIGHT":
            return (.roundabout, .slightRight)
        case "ROUNDABOUT_BACK":
            return (.roundabout, .uTurn)
        case "ROUNDABOUT_STRAIGHT", "ROUNDABOUT_CROSS":
            return (.roundabout, .straight)
        case "EXIT_ROUNDABOUT":
            return (.exitRoundabout, .straight)
        default:
            if code.contains("ROUNDABOUT") {
                return (code.contains("EXIT") ? .exitRoundabout : .roundabout, directionalModifier(from: code))
            }
            if code.contains("UTURN") {
                return (.turn, .uTurn)
            }
            if code.contains("EXIT") {
                return (.offRamp, directionalModifier(from: code))
            }
            if code.contains("MERGE") {
                return (.merge, directionalModifier(from: code))
            }
            if code.contains("LEFT") || code.contains("RIGHT") {
                return (.turn, directionalModifier(from: code))
            }
            return (.continue, .straight)
        }
    }

    private static func directionalModifier(from code: String) -> ManeuverModifier {
        if code.contains("SHARP_LEFT") { return .sharpLeft }
        if code.contains("SHARP_RIGHT") { return .sharpRight }
        if code.contains("SLIGHT_LEFT") || code.contains("BEAR_LEFT") { return .slightLeft }
        if code.contains("SLIGHT_RIGHT") || code.contains("BEAR_RIGHT") { return .slightRight }
        if code.contains("LEFT") { return .left }
        if code.contains("RIGHT") { return .right }
        return .straight
    }
}
