import Foundation

/// The KMZ that DJI Fly saves for a waypoint mission. DJI publishes a format for its
/// enterprise drones; this writes the dialect DJI Fly itself writes, which differs.
public struct MissionFile: Sendable {
    public let data: Data
    public let waypointCount: Int
    /// The drone the file is addressed to, as DJI Fly recorded it.
    public let drone: DroneCode

    public struct DroneCode: Sendable, Equatable {
        public let model: Int
        public let variant: Int

        /// What DJI Fly writes for the Mini 4 Pro and Mini 5 Pro. DJI does not publish codes
        /// for its consumer drones, so `rewritten(for:)` copies the real one from the controller.
        public static let mini = DroneCode(model: 68, variant: 0)
    }

    /// Writes one flight. Refuses one that fails its check.
    public init(_ flight: Flight, for drone: DroneCode = .mini, at date: Date = .now) throws(PlanError) {
        guard flight.check.blocking.isEmpty else { throw .unsafe(flight.check.blocking) }
        let config = Self.config(drone, speed: flight.waypoints.first?.speed ?? 5)
        let time = Int(date.timeIntervalSince1970 * 1000)
        let template = """
            <?xml version="1.0" encoding="UTF-8"?>
            <kml xmlns="http://www.opengis.net/kml/2.2" xmlns:wpml="http://www.uav.com/wpmz/1.0.2">
              <Document>
                <wpml:author>fly</wpml:author>
                <wpml:createTime>\(time)</wpml:createTime>
                <wpml:updateTime>\(time)</wpml:updateTime>
            \(config)
              </Document>
            </kml>

            """
        let waylines = """
            <?xml version="1.0" encoding="UTF-8"?>
            <kml xmlns="http://www.opengis.net/kml/2.2" xmlns:wpml="http://www.uav.com/wpmz/1.0.2">
              <Document>
            \(config)
                <Folder>
                  <wpml:templateId>0</wpml:templateId>
                  <wpml:executeHeightMode>relativeToStartPoint</wpml:executeHeightMode>
                  <wpml:waylineId>0</wpml:waylineId>
                  <wpml:distance>0</wpml:distance>
                  <wpml:duration>0</wpml:duration>
                  <wpml:autoFlightSpeed>\(Self.number(flight.waypoints.first?.speed ?? 5))</wpml:autoFlightSpeed>
            \(Self.placemarks(flight.waypoints))
                </Folder>
              </Document>
            </kml>

            """
        data = Zip.archive([("wpmz/template.kml", Data(template.utf8)), ("wpmz/waylines.wpml", Data(waylines.utf8))], at: date)
        waypointCount = flight.waypoints.count
        self.drone = drone
    }

    /// Reads a mission, such as one from the controller.
    public init(reading data: Data) throws(PlanError) {
        guard let waylines = try Zip.contents(of: "wpmz/waylines.wpml", in: data) else {
            throw .mission("This is not a DJI mission file")
        }
        let text = String(decoding: waylines, as: UTF8.self)
        guard text.contains("wpmz/1.0"), let model = Self.value("droneEnumValue", in: text).flatMap({ Int($0) }) else {
            throw .mission("This is not a DJI mission file")
        }
        self.data = data
        waypointCount = text.components(separatedBy: "<Placemark>").count - 1
        drone = DroneCode(model: model, variant: Self.value("droneSubEnumValue", in: text).flatMap { Int($0) } ?? 0)
    }

    private static func value(_ tag: String, in text: String) -> String? {
        guard let start = text.range(of: "<wpml:\(tag)>"),
              let end = text.range(of: "</wpml:\(tag)>", range: start.upperBound..<text.endIndex) else { return nil }
        return text[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func config(_ drone: DroneCode, speed: Double) -> String {
        """
            <wpml:missionConfig>
              <wpml:flyToWaylineMode>safely</wpml:flyToWaylineMode>
              <wpml:finishAction>goHome</wpml:finishAction>
              <wpml:exitOnRCLost>executeLostAction</wpml:exitOnRCLost>
              <wpml:executeRCLostAction>goBack</wpml:executeRCLostAction>
              <wpml:globalTransitionalSpeed>\(number(speed))</wpml:globalTransitionalSpeed>
              <wpml:droneInfo>
                <wpml:droneEnumValue>\(drone.model)</wpml:droneEnumValue>
                <wpml:droneSubEnumValue>\(drone.variant)</wpml:droneSubEnumValue>
              </wpml:droneInfo>
            </wpml:missionConfig>
        """
    }

    private static func placemarks(_ waypoints: [Waypoint]) -> String {
        var groupID = 0, actionID = 0
        func group(from start: Int, to end: Int, _ function: String, _ parameters: [(String, String)]) -> String {
            groupID += 1
            actionID += 1
            let lines = parameters.map { "                  <wpml:\($0.0)>\($0.1)</wpml:\($0.0)>" }.joined(separator: "\n")
            return """
                    <wpml:actionGroup>
                      <wpml:actionGroupId>\(groupID)</wpml:actionGroupId>
                      <wpml:actionGroupStartIndex>\(start)</wpml:actionGroupStartIndex>
                      <wpml:actionGroupEndIndex>\(end)</wpml:actionGroupEndIndex>
                      <wpml:actionGroupMode>parallel</wpml:actionGroupMode>
                      <wpml:actionTrigger>
                        <wpml:actionTriggerType>reachPoint</wpml:actionTriggerType>
                      </wpml:actionTrigger>
                      <wpml:action>
                        <wpml:actionId>\(actionID)</wpml:actionId>
                        <wpml:actionActuatorFunc>\(function)</wpml:actionActuatorFunc>
                        <wpml:actionActuatorFuncParam>
                \(lines)
                        </wpml:actionActuatorFuncParam>
                      </wpml:action>
                    </wpml:actionGroup>
                """
        }

        return waypoints.enumerated().map { index, waypoint in
            var groups: [String] = []
            switch waypoint.action {
            case .photo:
                groups.append(group(from: index, to: index, "takePhoto", [
                    ("payloadPositionIndex", "0"), ("useGlobalPayloadLensIndex", "0"),
                ]))
            case .startVideo: groups.append(group(from: index, to: index, "startRecord", [("payloadPositionIndex", "0")]))
            case .stopVideo: groups.append(group(from: index, to: index, "stopRecord", [("payloadPositionIndex", "0")]))
            case nil: break
            }
            if index == 0 {
                groups.append(group(from: 0, to: 0, "gimbalRotate", [
                    ("gimbalHeadingYawBase", "aircraft"), ("gimbalRotateMode", "absoluteAngle"),
                    ("gimbalPitchRotateEnable", "1"), ("gimbalPitchRotateAngle", number(waypoint.tilt)),
                    ("gimbalRollRotateEnable", "1"), ("gimbalRollRotateAngle", "0"),
                    ("gimbalYawRotateEnable", "0"), ("gimbalYawRotateAngle", "0"),
                    ("gimbalRotateTimeEnable", "0"), ("gimbalRotateTime", "0"), ("payloadPositionIndex", "0"),
                ]))
            }
            // Moves the camera to the next tilt on the way there, then holds it for as long
            // as the tilt stays the same.
            if index + 1 < waypoints.count, index == 0 || waypoints[index + 1].tilt != waypoint.tilt {
                let tilt = waypoints[index + 1].tilt
                var end = index + 1
                while end + 1 < waypoints.count, waypoints[end + 1].tilt == tilt { end += 1 }
                groups.append(group(from: index, to: end, "gimbalEvenlyRotate", [
                    ("gimbalPitchRotateAngle", number(tilt)), ("gimbalRollRotateAngle", "0"), ("payloadPositionIndex", "0"),
                ]))
            }

            let (mode, angle, target) = switch waypoint.facing {
            case .path: ("followWayline", 0.0, "0.000000,0.000000,0.000000")
            case .bearing(let bearing): ("smoothTransition", bearing > 180 ? bearing - 360 : bearing, "0.000000,0.000000,0.000000")
            case .place(let place, let height):
                ("towardPOI", 0.0, String(format: "%.6f,%.6f,%.6f", place.latitude, place.longitude, height))
            }
            let stops = waypoint.stops || index == 0 || index == waypoints.count - 1
            let turn = stops ? "toPointAndStopWithContinuityCurvature" : "toPointAndPassWithContinuityCurvature"
            return """
                      <Placemark>
                        <Point>
                          <coordinates>
                            \(String(format: "%.13f,%.13f", waypoint.place.longitude, waypoint.place.latitude))
                          </coordinates>
                        </Point>
                        <wpml:index>\(index)</wpml:index>
                        <wpml:executeHeight>\(number(waypoint.height))</wpml:executeHeight>
                        <wpml:waypointSpeed>\(number(waypoint.speed))</wpml:waypointSpeed>
                        <wpml:waypointHeadingParam>
                          <wpml:waypointHeadingMode>\(mode)</wpml:waypointHeadingMode>
                          <wpml:waypointHeadingAngle>\(number(angle))</wpml:waypointHeadingAngle>
                          <wpml:waypointPoiPoint>\(target)</wpml:waypointPoiPoint>
                          <wpml:waypointHeadingAngleEnable>\(stops ? 1 : 0)</wpml:waypointHeadingAngleEnable>
                          <wpml:waypointHeadingPathMode>followBadArc</wpml:waypointHeadingPathMode>
                          <wpml:waypointHeadingPoiIndex>0</wpml:waypointHeadingPoiIndex>
                        </wpml:waypointHeadingParam>
                        <wpml:waypointTurnParam>
                          <wpml:waypointTurnMode>\(turn)</wpml:waypointTurnMode>
                          <wpml:waypointTurnDampingDist>0</wpml:waypointTurnDampingDist>
                        </wpml:waypointTurnParam>
                        <wpml:useStraightLine>0</wpml:useStraightLine>
                \(groups.joined(separator: "\n"))
                        <wpml:waypointGimbalHeadingParam>
                          <wpml:waypointGimbalPitchAngle>\(number(waypoint.tilt))</wpml:waypointGimbalPitchAngle>
                          <wpml:waypointGimbalYawAngle>0</wpml:waypointGimbalYawAngle>
                        </wpml:waypointGimbalHeadingParam>
                      </Placemark>
                """
        }.joined(separator: "\n")
    }

    /// One decimal, without a trailing ".0" or a "-0".
    private static func number(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }
}
