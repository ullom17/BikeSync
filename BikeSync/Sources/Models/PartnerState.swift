import Foundation
import CoreLocation

/// Destination model for navigation, home base, and peer route syncing
public struct NavDestination: Codable, Equatable, Hashable, Identifiable {
    public var id: String { "\(name)-\(latitude)-\(longitude)" }
    public let name: String
    public let subtitle: String
    public let latitude: Double
    public let longitude: Double
    
    public init(name: String, subtitle: String = "", latitude: Double, longitude: Double) {
        self.name = name
        self.subtitle = subtitle
        self.latitude = latitude
        self.longitude = longitude
    }
    
    public var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

/// Telemetry packet exchanged between cyclists over MultipeerConnectivity
public struct PartnerState: Codable, Equatable {
    public let riderName: String
    public let latitude: Double
    public let longitude: Double
    public let altitude: Double
    public let speedMph: Double
    public let course: Double
    public let timestamp: TimeInterval
    public let isTalking: Bool
    public let batteryLevel: Float
    
    public init(
        riderName: String,
        coordinate: CLLocationCoordinate2D,
        altitude: Double,
        speedMph: Double,
        course: Double,
        isTalking: Bool,
        batteryLevel: Float
    ) {
        self.riderName = riderName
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
