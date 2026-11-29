import Foundation
import CoreLocation
import OSLog

private let logger = Logger(subsystem: "com.bikesync.app", category: "LocationManager")

public final class LocationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published public private(set) var userLocation: CLLocation?
    @Published public private(set) var userHeading: CLHeading?
    @Published public private(set) var currentSpeedMph: Double = 0.0
    @Published public private(set) var currentAltitudeFeet: Double = 0.0
    @Published public private(set) var cardinalHeading: String = "N"
    @Published public private(set) var authorizationStatus: CLAuthorizationStatus = .notDetermined
    @Published public private(set) var gpsAccuracyFeet: Double = 0.0
    
    private let locationManager = CLLocationManager()
    
    /// Fallback coordinate (e.g., Denver/US center) used only if user searches indoors before GPS locks
    public var effectiveCoordinate: CLLocationCoordinate2D {
        userLocation?.coordinate ?? CLLocationCoordinate2D(latitude: 39.7392, longitude: -104.9903)
    }
    
    public override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = 1.0
        locationManager.activityType = .fitness
        locationManager.pausesLocationUpdatesAutomatically = false
        authorizationStatus = locationManager.authorizationStatus
    }
    
    public func requestPermissions() {
        let status = locationManager.authorizationStatus
        if status == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        } else if status == .authorizedWhenInUse || status == .authorizedAlways {
            startTracking()
        }
    }
    
    private func startTracking() {
        locationManager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() {
            locationManager.startUpdatingHeading()
        }
    }
    
    public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        DispatchQueue.main.async {
            self.authorizationStatus = manager.authorizationStatus
            if manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways {
                self.startTracking()
            }
        }
    }
    
    public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        DispatchQueue.main.async {
            self.userLocation = location
            let speedMps = max(0, location.speed)
            self.currentSpeedMph = speedMps * 2.23694
            self.currentAltitudeFeet = location.altitude * 3.28084
            self.gpsAccuracyFeet = max(0, location.horizontalAccuracy * 3.28084)
            
            if self.userHeading == nil && location.course >= 0 {
                self.cardinalHeading = Self.cardinalDirection(from: location.course)
            }
        }
    }
    
    public func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        DispatchQueue.main.async {
            self.userHeading = newHeading
            let heading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
            if heading >= 0 {
                self.cardinalHeading = Self.cardinalDirection(from: heading)
            }
        }
    }
    
    public var currentHeadingDegrees: Double {
        if let th = userHeading?.trueHeading, th >= 0 { return th }
        if let mh = userHeading?.magneticHeading, mh >= 0 { return mh }
        if let course = userLocation?.course, course >= 0 { return course }
        return 0.0
    }
    
    public func distanceToPartnerInFeet(_ partnerCoord: CLLocationCoordinate2D) -> Double? {
        let baseCoord = effectiveCoordinate
        let myLoc = CLLocation(latitude: baseCoord.latitude, longitude: baseCoord.longitude)
        let partnerLoc = CLLocation(latitude: partnerCoord.latitude, longitude: partnerCoord.longitude)
        let meters = myLoc.distance(from: partnerLoc)
        return meters * 3.28084
    }
    
    public func bearingToPartner(_ partnerCoord: CLLocationCoordinate2D) -> Double? {
        let myCoord = effectiveCoordinate
        
        let lat1 = myCoord.latitude.toRadians()
        let lon1 = myCoord.longitude.toRadians()
        let lat2 = partnerCoord.latitude.toRadians()
        let lon2 = partnerCoord.longitude.toRadians()
        
        let dLon = lon2 - lon1
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let radiansBearing = atan2(y, x)
        
        var degrees = radiansBearing.toDegrees()
        if degrees < 0 { degrees += 360 }
        return degrees
    }
    
    public func relativeAngleToPartner(_ partnerCoord: CLLocationCoordinate2D) -> Double? {
        guard let absoluteBearing = bearingToPartner(partnerCoord) else { return nil }
        let myHeading = currentHeadingDegrees
        var relative = absoluteBearing - myHeading
        if relative < 0 { relative += 360 }
        return relative
    }
    
    private static func cardinalDirection(from degrees: Double) -> String {
        let directions = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let index = Int((degrees + 22.5) / 45.0) & 7
        return directions[index]
    }
}

extension Double {
    func toRadians() -> Double { self * .pi / 180.0 }
    func toDegrees() -> Double { self * 180.0 / .pi }
}
