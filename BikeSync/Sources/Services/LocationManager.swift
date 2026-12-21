import Foundation
import CoreLocation
import CoreBluetooth
import CoreMotion
import OSLog

private let logger = Logger(subsystem: "com.bikesync.app", category: "LocationManager")

/// Combines High-Accuracy GPS, Barometric Altimeter Hill Grade %, Differential GPS Baseline Calibration, and CoreBluetooth BLE RSSI Proximity Ranging
public final class LocationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published public private(set) var userLocation: CLLocation?
    @Published public private(set) var currentSpeedMph: Double = 0.0
    @Published public private(set) var currentAltitudeFeet: Double = 0.0
    @Published public private(set) var currentGradePercent: Double = 0.0
    @Published public private(set) var cardinalHeading: String = "N"
    @Published public private(set) var currentHeadingDegrees: Double = 0.0
    @Published public private(set) var authorizationStatus: CLAuthorizationStatus = .notDetermined
    @Published public private(set) var gpsAccuracyFeet: Double = 0.0
    
    /// Bluetooth LE RSSI estimated distance in feet when partner is within close proximity (0 - 35 ft)
    @Published public private(set) var bleEstimatedDistanceFeet: Double?
    @Published public private(set) var latestPartnerRSSI: Int?
    
    private let locationManager = CLLocationManager()
    private let altimeter = CMAltimeter()
    private var latestBarometricRelativeMeters: Double?
    private var lastGradeAnchorLocation: CLLocation?
    private var lastGradeAnchorBaroMeters: Double?
    private var smoothedGradePercent: Double = 0.0
    
    // Differential GPS Calibration Offset (cancels satellite multipath drift when two phones are side-by-side)
    private var dgpsLatOffset: Double = 0.0
    private var dgpsLonOffset: Double = 0.0
    private var hasCalibratedDGPS: Bool = false
    
    // CoreBluetooth BLE Proximity Ranging (Runs on dedicated background queue ONLY after Multipeer is paired so it never jams BLE discovery!)
    private let bleServiceUUID = CBUUID(string: "B14E594E-C001-4A77-8888-B14E594EC001")
    private let bleQueue = DispatchQueue(label: "com.bikesync.bleRangingQueue", qos: .utility)
    private var centralManager: CBCentralManager?
    private var peripheralManager: CBPeripheralManager?
    private var isBLERangingEnabled: Bool = false
    private var smoothedRSSI: Double = -55.0
    private var lastRSSIUpdateTime: TimeInterval = 0
    private var lastBLEMainPublishTime: TimeInterval = 0
    
    // Throttling timestamps to prevent 60Hz SwiftUI redraw storms
    private var lastHeadingUIUpdateTime: TimeInterval = 0
    
    public var effectiveCoordinate: CLLocationCoordinate2D {
        userLocation?.coordinate ?? CLLocationCoordinate2D(latitude: 39.7392, longitude: -104.9903)
    }
    
    public var hasValidGPSFix: Bool {
        userLocation != nil
    }
    
    public var isBackgroundLocationEnabled: Bool {
        locationManager.allowsBackgroundLocationUpdates
    }
    
    public override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        // kCLDistanceFilterNone gives steady 1.0 Hz updates for silky linear map gliding
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.headingFilter = 5.0
        locationManager.activityType = .fitness
        locationManager.pausesLocationUpdatesAutomatically = false
        if let bgModes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String],
           bgModes.contains("location") {
            locationManager.allowsBackgroundLocationUpdates = true
            locationManager.showsBackgroundLocationIndicator = true
        }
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
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, _ in
                guard let self = self, let relMeters = data?.relativeAltitude.doubleValue else { return }
                self.latestBarometricRelativeMeters = relMeters
            }
        }
    }
    
    // MARK: - CoreBluetooth Close-Range RSSI Ranging
    /// Only enable BLE RSSI ranging AFTER MultipeerConnectivity has paired so continuous BLE scanning never starves Multipeer discovery
    public func setBLEProximityRangingActive(_ active: Bool) {
        bleQueue.async { [weak self] in
            guard let self = self else { return }
            guard self.isBLERangingEnabled != active else { return }
            self.isBLERangingEnabled = active
            
            if active {
                if self.centralManager == nil {
                    self.centralManager = CBCentralManager(delegate: self, queue: self.bleQueue)
                } else if self.centralManager?.state == .poweredOn {
                    self.centralManager?.scanForPeripherals(
                        withServices: [self.bleServiceUUID],
                        options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
                    )
                }
                
                if self.peripheralManager == nil {
                    self.peripheralManager = CBPeripheralManager(delegate: self, queue: self.bleQueue)
                } else if self.peripheralManager?.state == .poweredOn {
                    let advertisementData: [String: Any] = [
                        CBAdvertisementDataServiceUUIDsKey: [self.bleServiceUUID],
                        CBAdvertisementDataLocalNameKey: "BikeSync"
                    ]
                    self.peripheralManager?.startAdvertising(advertisementData)
                }
            } else {
                self.centralManager?.stopScan()
                self.peripheralManager?.stopAdvertising()
                DispatchQueue.main.async {
                    self.bleEstimatedDistanceFeet = nil
                    self.latestPartnerRSSI = nil
                }
            }
        }
    }
    
    // MARK: - CLLocationManagerDelegate
    public func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        DispatchQueue.main.async {
            self.authorizationStatus = manager.authorizationStatus
            if manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways {
                self.startTracking()
            }
        }
    }
    
    public func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last, location.horizontalAccuracy >= 0 else { return }
        
        let rawSpeedMps = max(0, location.speed)
        // Clean deadband below 0.8 mph so stationary GPS drift shows 0.0 MPH
        let speedMph = rawSpeedMps < 0.35 ? 0.0 : (rawSpeedMps * 2.23694)
        let altFeet = location.altitude * 3.28084
        let accFeet = max(3.0, location.horizontalAccuracy * 3.28084)
        
        self.userLocation = location
        if abs(self.currentSpeedMph - speedMph) >= 0.1 || speedMph == 0.0 {
            self.currentSpeedMph = speedMph
        }
        if abs(self.currentAltitudeFeet - altFeet) >= 2.0 {
            self.currentAltitudeFeet = altFeet
        }
        if abs(self.gpsAccuracyFeet - accFeet) >= 2.0 {
            self.gpsAccuracyFeet = accFeet
        }
        
        // Calculate live Hill Grade % using Barometric Altimeter (or GPS altitude fallback) over 10m horizontal windows
        if speedMph < 1.2 {
            if abs(self.currentGradePercent) >= 0.2 {
                self.currentGradePercent = 0.0
            }
        } else if let anchorLoc = lastGradeAnchorLocation {
            let horizDistMeters = location.distance(from: anchorLoc)
            if horizDistMeters >= 10.0 {
                let deltaVertMeters: Double
                if let currentBaro = latestBarometricRelativeMeters, let anchorBaro = lastGradeAnchorBaroMeters {
                    deltaVertMeters = currentBaro - anchorBaro
                } else {
                    deltaVertMeters = location.altitude - anchorLoc.altitude
                }
                let rawGrade = max(-24.0, min(24.0, (deltaVertMeters / horizDistMeters) * 100.0))
                smoothedGradePercent = (smoothedGradePercent * 0.6) + (rawGrade * 0.4)
                if abs(self.currentGradePercent - smoothedGradePercent) >= 0.2 {
                    self.currentGradePercent = smoothedGradePercent
                }
                lastGradeAnchorLocation = location
                lastGradeAnchorBaroMeters = latestBarometricRelativeMeters
            }
        } else {
            lastGradeAnchorLocation = location
            lastGradeAnchorBaroMeters = latestBarometricRelativeMeters
        }
        
        if location.course >= 0 && speedMph > 2.2 {
            let smoothed = smoothAngle(current: self.currentHeadingDegrees, target: location.course, alpha: 0.45)
            self.currentHeadingDegrees = smoothed
            let newCardinal = Self.cardinalDirection(from: smoothed)
            if self.cardinalHeading != newCardinal {
                self.cardinalHeading = newCardinal
            }
        }
    }
    
    public func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        // When moving at cycling speed, GPS course drives heading cleanly without handlebar vibration jitter
        guard currentSpeedMph <= 2.8 else { return }
        
        let now = Date().timeIntervalSince1970
        // Throttle heading UI updates to max 4 Hz (every 0.25s) so magnetometer never floods SwiftUI
        guard (now - lastHeadingUIUpdateTime) >= 0.25 else { return }
        lastHeadingUIUpdateTime = now
        
        let rawHeading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        guard rawHeading >= 0 else { return }
        
        let smoothed = smoothAngle(current: self.currentHeadingDegrees, target: rawHeading, alpha: 0.35)
        if abs(self.currentHeadingDegrees - smoothed) >= 3.0 {
            self.currentHeadingDegrees = smoothed
            let newCardinal = Self.cardinalDirection(from: smoothed)
            if self.cardinalHeading != newCardinal {
                self.cardinalHeading = newCardinal
            }
        }
    }
    
    private func smoothAngle(current: Double, target: Double, alpha: Double) -> Double {
        var delta = (target - current).truncatingRemainder(dividingBy: 360.0)
        if delta > 180.0 { delta -= 360.0 }
        if delta < -180.0 { delta += 360.0 }
        var result = (current + delta * alpha).truncatingRemainder(dividingBy: 360.0)
        if result < 0 { result += 360.0 }
        return result
    }
    
    // MARK: - Differential GPS & BLE Sensor-Fused Partner Distance
    
    /// Calibrates the satellite multipath offset between two phones when they are right next to each other (~2 ft)
    public func calibrateSideBySideOffset(with partnerState: PartnerState) {
        guard let myLoc = userLocation else { return }
        dgpsLatOffset = myLoc.coordinate.latitude - partnerState.latitude
        dgpsLonOffset = myLoc.coordinate.longitude - partnerState.longitude
        hasCalibratedDGPS = true
        logger.info("Calibrated Side-by-Side DGPS offset: dLat=\(self.dgpsLatOffset), dLon=\(self.dgpsLonOffset)")
    }
    
    public func resetDGPSCalibration() {
        dgpsLatOffset = 0.0
        dgpsLonOffset = 0.0
        hasCalibratedDGPS = false
    }
    
    /// Returns the DGPS-corrected coordinate of the partner
    public func correctedPartnerCoordinate(for partner: PartnerState) -> CLLocationCoordinate2D {
        guard hasCalibratedDGPS else { return partner.coordinate }
        return CLLocationCoordinate2D(
            latitude: partner.latitude + dgpsLatOffset,
            longitude: partner.longitude + dgpsLonOffset
        )
    }
    
    /// Sensor-fused distance in feet combining Differential GPS, GPS Error-Circle Compensation, and BLE RSSI
    public func fusedDistanceToPartnerInFeet(_ partner: PartnerState, isVirtualDemo: Bool = false) -> Double {
        let baseCoord = effectiveCoordinate
        let myLoc = CLLocation(latitude: baseCoord.latitude, longitude: baseCoord.longitude)
        
        if isVirtualDemo {
            let pLoc = CLLocation(latitude: partner.latitude, longitude: partner.longitude)
            return myLoc.distance(from: pLoc) * 3.28084
        }
        
        // Auto-calibrate initial multipath bias if phones just paired and raw GPS difference is within combined GPS uncertainty circle
        let rawPartnerLoc = CLLocation(latitude: partner.latitude, longitude: partner.longitude)
        let rawMeters = myLoc.distance(from: rawPartnerLoc)
        let myAccMeters = max(2.0, userLocation?.horizontalAccuracy ?? 8.0)
        let partnerAccMeters = max(2.0, partner.horizontalAccuracyMeters)
        let combinedUncertaintyMeters = (myAccMeters + partnerAccMeters) * 0.85
        
        if !hasCalibratedDGPS && rawMeters <= max(18.0, combinedUncertaintyMeters) && currentSpeedMph < 2.0 && partner.speedMph < 2.0 {
            // Phones are stationary and inside each other's GPS error circle at pairing time -> auto-zero multipath bias!
            calibrateSideBySideOffset(with: partner)
        }
        
        let correctedCoord = correctedPartnerCoordinate(for: partner)
        let correctedPartnerLoc = CLLocation(latitude: correctedCoord.latitude, longitude: correctedCoord.longitude)
        let dgpsMeters = myLoc.distance(from: correctedPartnerLoc)
        let dgpsFeet = dgpsMeters * 3.28084
        
        // Check if fresh BLE RSSI close-range reading (< 4 seconds old) is available
        let now = Date().timeIntervalSince1970
        if let bleFeet = bleEstimatedDistanceFeet, (now - lastRSSIUpdateTime) < 4.5 {
            if bleFeet < 18.0 && dgpsFeet < 65.0 {
                // Within close range (< 18 ft), BLE radio signal strength is much more accurate than satellite multipath
                return max(1.0, (bleFeet * 0.75) + (dgpsFeet * 0.25))
            } else if bleFeet < 40.0 && dgpsFeet < 80.0 {
                return (bleFeet * 0.45) + (dgpsFeet * 0.55)
            }
        }
        
        // Subtract residual GPS noise floor when stationary or inside overlapping accuracy radius
        let noiseFloorMeters = min(myAccMeters, partnerAccMeters) * 0.65
        let compensatedMeters = max(0.5, dgpsMeters - (dgpsMeters < combinedUncertaintyMeters ? noiseFloorMeters : 0))
        return compensatedMeters * 3.28084
    }
    
    public func distanceToCoordinateInFeet(_ coord: CLLocationCoordinate2D) -> Double? {
        let baseCoord = effectiveCoordinate
        let myLoc = CLLocation(latitude: baseCoord.latitude, longitude: baseCoord.longitude)
        let targetLoc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        return myLoc.distance(from: targetLoc) * 3.28084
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

// MARK: - CoreBluetooth BLE RSSI Ranging Delegates
extension LocationManager: CBCentralManagerDelegate, CBPeripheralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn && isBLERangingEnabled {
            central.scanForPeripherals(
                withServices: [bleServiceUUID],
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
            )
        }
    }
    
    public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String : Any], rssi RSSI: NSNumber) {
        let rssiVal = RSSI.intValue
        guard rssiVal < 0 && rssiVal > -105 else { return }
        
        let now = Date().timeIntervalSince1970
        if (now - lastRSSIUpdateTime) > 5.0 {
            smoothedRSSI = Double(rssiVal)
        } else {
            smoothedRSSI = (smoothedRSSI * 0.65) + (Double(rssiVal) * 0.35)
        }
        lastRSSIUpdateTime = now
        
        // Throttle main-thread publication to at most once every 1.2s
        guard (now - lastBLEMainPublishTime) >= 1.2 else { return }
        lastBLEMainPublishTime = now
        
        let txPower = -54.0
        let distanceMeters = pow(10.0, (txPower - smoothedRSSI) / (10.0 * 2.2))
        let distanceFeet = max(1.0, min(150.0, distanceMeters * 3.28084))
        let roundedRSSI = Int(smoothedRSSI)
        
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.latestPartnerRSSI = roundedRSSI
            if abs((self.bleEstimatedDistanceFeet ?? 0) - distanceFeet) >= 1.5 {
                self.bleEstimatedDistanceFeet = distanceFeet
            }
        }
    }
    
    public func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        if peripheral.state == .poweredOn && isBLERangingEnabled {
            let advertisementData: [String: Any] = [
                CBAdvertisementDataServiceUUIDsKey: [bleServiceUUID],
                CBAdvertisementDataLocalNameKey: "BikeSync"
            ]
            peripheral.startAdvertising(advertisementData)
        }
    }
}

extension Double {
    func toRadians() -> Double { self * .pi / 180.0 }
    func toDegrees() -> Double { self * 180.0 / .pi }
}
