import Foundation
import CoreLocation

/// Telemetry packet exchanged between cyclists over MultipeerConnectivity
public struct PartnerState: Codable, Equatable {
    public let latitude: Double
    public let longitude: Double
    public let altitude: Double
    public let speedMph: Double
    public let course: Double
    public let timestamp: TimeInterval
    public let isTalking: Bool
    public let batteryLevel: Float
    
    public init(
        coordinate: CLLocationCoordinate2D,
        altitude: Double,
        speedMph: Double,
        course: Double,
        isTalking: Bool,
        batteryLevel: Float
    ) {
        self.latitude = coordinate.latitude
        self.longitude = coordinate.longitude
        self.altitude = altitude
        self.speedMph = speedMph
        self.course = course
        self.timestamp = Date().timeIntervalSince1970
        self.isTalking = isTalking
        self.batteryLevel = batteryLevel
    }
    
    public var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

/// Packet envelope for sending diverse message types over the ad-hoc radio
public enum BikeSyncMessage: Codable {
    case telemetry(PartnerState)
    case setDestination(NavDestination)
    case clearDestination
    case ping(TimeInterval)
    case pong(TimeInterval)
}
