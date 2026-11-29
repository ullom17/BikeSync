import Foundation
import CoreLocation
import OSLog

private let logger = Logger(subsystem: "com.bikesync.app", category: "LocationManager")

public final class LocationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published public private(set) var userLocation: CLLocation?
    @Published public private(set) var userHeading: CLHeading?
    @Published public private(set) var currentSpeedMph: Double = 0.0
    
    private let locationManager = CLLocationManager()
    
    public override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = 1.0
        locationManager.activityType = .fitness
        locationManager.pausesLocationUpdatesAutomatically = false
    }
    
    public func requestPermissions() {
        locationManager.requestWhenInUseAuthorization()
        locationManager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() {
            locationManager.startUpdatingHeading()
        }
    }
    
    public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        if status == .authorizedWhenInUse || status == .authorizedAlways {
            // Enable background updates once authorized
            manager.allowsBackgroundLocationUpdates = true
            manager.startUpdatingLocation()
        }
    }
    
    public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        DispatchQueue.main.async {
            self.userLocation = location
            let speedMps = max(0, location.speed)
            self.currentSpeedMph = speedMps * 2.23694
        }
    }
    
    public func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        DispatchQueue.main.async {
            self.userHeading = newHeading
        }
    }
    
    public func distanceToPartnerInFeet(_ partnerCoord: CLLocationCoordinate2D) -> Double? {
        guard let myLoc = userLocation else { return nil }
        let partnerLoc = CLLocation(latitude: partnerCoord.latitude, longitude: partnerCoord.longitude)
        let meters = myLoc.distance(from: partnerLoc)
        return meters * 3.28084
    }
    
    public func bearingToPartner(_ partnerCoord: CLLocationCoordinate2D) -> Double? {
        guard let myLoc = userLocation else { return nil }
        
        let lat1 = myLoc.coordinate.latitude.toRadians()
        let lon1 = myLoc.coordinate.longitude.toRadians()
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
        let myHeading = userHeading?.trueHeading ?? userLocation?.course ?? 0.0
        guard myHeading >= 0 else { return absoluteBearing }
        
        var relative = absoluteBearing - myHeading
        if relative < 0 { relative += 360 }
        return relative
    }
}

extension Double {
    func toRadians() -> Double { self * .pi / 180.0 }
    func toDegrees() -> Double { self * 180.0 / .pi }
}
