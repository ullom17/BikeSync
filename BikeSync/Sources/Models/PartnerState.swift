import Foundation
import CoreLocation

/// Destination model for navigation, home base, saved places, and multi-stop ride plans
public struct NavDestination: Codable, Equatable, Hashable, Identifiable {
    public var id: String { "\(name)-\(String(format: "%.5f", latitude))-\(String(format: "%.5f", longitude))" }
    public var name: String
    public var subtitle: String
    public let latitude: Double
    public let longitude: Double
    public var categoryIcon: String
    
    public init(name: String, subtitle: String = "", latitude: Double, longitude: Double, categoryIcon: String = "mappin.circle.fill") {
        self.name = name
        self.subtitle = subtitle
        self.latitude = latitude
        self.longitude = longitude
        self.categoryIcon = categoryIcon
    }
    
    public var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

/// Complete Multi-Stop Ride Plan payload synced between riding partners
public struct SharedRidePlan: Codable, Equatable {
    public let senderName: String
    public let stops: [NavDestination]
    public let activeStopIndex: Int
    
    public init(senderName: String, stops: [NavDestination], activeStopIndex: Int) {
        self.senderName = senderName
        self.stops = stops
        self.activeStopIndex = activeStopIndex
    }
}

/// Saved / Trusted Riding Partner record for automatic reconnection and management
public struct SavedPartner: Codable, Equatable, Identifiable {
    public var id: String { displayName }
    public var displayName: String
    public var customNickname: String
    public var lastConnectedDate: Date
    public var autoReconnect: Bool
    
    public init(displayName: String, customNickname: String = "", lastConnectedDate: Date = Date(), autoReconnect: Bool = true) {
        self.displayName = displayName
        self.customNickname = customNickname.isEmpty ? displayName : customNickname
        self.lastConnectedDate = lastConnectedDate
        self.autoReconnect = autoReconnect
    }
}

/// Quick preset tactical alert pings between riders
public enum QuickAlertPing: String, Codable, CaseIterable, Identifiable {
    case needHelpStop = "🚨 Need Help / Mechanical — Please Stop!"
    case slowDown = "Slow Down / Hold Up!"
    case stoppingAhead = "Stopping Ahead for Break"
    case hazard = "Caution / Hazard on Trail Ahead"
    case checkIn = "Audio Check / Can You Hear Me?"
    case allGood = "All Good / Keep Rolling 👍"
    
    public var id: String { rawValue }
    
    public var icon: String {
        switch self {
        case .needHelpStop: return "exclamationmark.octagon.fill"
        case .slowDown: return "hand.raised.fill"
        case .stoppingAhead: return "pause.circle.fill"
        case .hazard: return "exclamationmark.triangle.fill"
        case .checkIn: return "waveform.badge.mic"
        case .allGood: return "hand.thumbsup.fill"
        }
    }
}

/// Telemetry packet exchanged between cyclists over MultipeerConnectivity
public struct PartnerState: Codable, Equatable {
    public let riderName: String
    public let latitude: Double
    public let longitude: Double
    public let horizontalAccuracyMeters: Double
    public let altitude: Double
    public let speedMph: Double
    public let course: Double
    public let timestamp: TimeInterval
    public let isTalking: Bool
    public let batteryLevel: Float
    
    public init(
        riderName: String,
        coordinate: CLLocationCoordinate2D,
        horizontalAccuracyMeters: Double = 5.0,
        altitude: Double,
        speedMph: Double,
        course: Double,
        isTalking: Bool,
        batteryLevel: Float
    ) {
        self.riderName = riderName
        self.latitude = coordinate.latitude
        self.longitude = coordinate.longitude
        self.horizontalAccuracyMeters = max(1.0, horizontalAccuracyMeters)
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
    case syncRidePlan(SharedRidePlan)
    case clearDestination
    case quickPing(sender: String, alert: QuickAlertPing)
    case calibrateSideBySide
    case ping(TimeInterval)
    case pong(TimeInterval)
}
