import Foundation
import MapKit
import CoreLocation
import Combine
import OSLog

private let logger = Logger(subsystem: "com.bikesync.app", category: "NavigationManager")

public struct NavDestination: Codable, Equatable {
    public let name: String
    public let latitude: Double
    public let longitude: Double
    
    public var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

public final class NavigationManager: NSObject, ObservableObject {
    @Published public var homeBase: NavDestination?
    @Published public var currentDestination: NavDestination?
    @Published public var activeRoute: MKRoute?
    @Published public var routePolyline: MKPolyline?
    @Published public var remainingDistanceMiles: Double?
    @Published public var estimatedTimeMinutes: Double?
    
    // Breadcrumbs for 100% offline retracing
    @Published public private(set) var breadcrumbs: [CLLocationCoordinate2D] = []
    @Published public var isReverseBreadcrumbActive: Bool = false
    
    // Search Autocomplete Results
    @Published public var searchResults: [MKLocalSearchCompletion] = []
    private var searchCompleter = MKLocalSearchCompleter()
    
    private let homeDefaultsKey = "com.bikesync.homeBase"
    private var lastRecordedBreadcrumb: CLLocation?
    
    public override init() {
        super.init()
        loadSavedHomeBase()
        searchCompleter.delegate = self
        searchCompleter.resultTypes = [.address, .pointOfInterest]
    }
    
    // MARK: - Home Base Management
    public func setHomeBase(to coordinate: CLLocationCoordinate2D, name: String = "Start Point / Home") {
        let dest = NavDestination(name: name, latitude: coordinate.latitude, longitude: coordinate.longitude)
        self.homeBase = dest
        if let encoded = try? JSONEncoder().encode(dest) {
            UserDefaults.standard.set(encoded, forKey: homeDefaultsKey)
        }
    }
    
    private func loadSavedHomeBase() {
        if let data = UserDefaults.standard.data(forKey: homeDefaultsKey),
           let saved = try? JSONDecoder().decode(NavDestination.self, from: data) {
            self.homeBase = saved
        }
    }
    
    public func navigateToHome(from currentLoc: CLLocationCoordinate2D) {
        guard let home = homeBase else { return }
        setDestination(home, from: currentLoc)
    }
    
    // MARK: - Destination & Routing
    public func setDestination(_ destination: NavDestination, from currentLoc: CLLocationCoordinate2D) {
        self.currentDestination = destination
        self.isReverseBreadcrumbActive = false
        calculateRoute(from: currentLoc, to: destination.coordinate)
    }
    
    public func clearDestination() {
        self.currentDestination = nil
        self.activeRoute = nil
        self.routePolyline = nil
        self.remainingDistanceMiles = nil
        self.estimatedTimeMinutes = nil
        self.isReverseBreadcrumbActive = false
    }
    
    public func calculateRoute(from start: CLLocationCoordinate2D, to end: CLLocationCoordinate2D) {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: start))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: end))
        request.transportType = .walking // Best proxy for cycling paths
        
        let directions = MKDirections(request: request)
        directions.calculate { [weak self] response, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let route = response?.routes.first {
                    self.activeRoute = route
                    self.routePolyline = route.polyline
                    self.remainingDistanceMiles = route.distance * 0.000621371 // meters to miles
                    self.estimatedTimeMinutes = (route.expectedTravelTime / 60.0) * 0.35 // adjusted for cycling speed vs walking
                } else {
                    logger.info("Online route unavailable (offline/dead zone). Falling back to direct bearing line.")
                    // Offline fallback: draw a straight vector line
                    let coords = [start, end]
                    self.routePolyline = MKPolyline(coordinates: coords, count: 2)
                    let loc1 = CLLocation(latitude: start.latitude, longitude: start.longitude)
                    let loc2 = CLLocation(latitude: end.latitude, longitude: end.longitude)
                    self.remainingDistanceMiles = loc1.distance(from: loc2) * 0.000621371
                }
            }
        }
    }
    
    // MARK: - Breadcrumb Offline Retrace
    public func recordBreadcrumb(_ location: CLLocation) {
        if let last = lastRecordedBreadcrumb {
            if location.distance(from: last) >= 10.0 { // Record every 10 meters
                breadcrumbs.append(location.coordinate)
                lastRecordedBreadcrumb = location
            }
        } else {
            breadcrumbs.append(location.coordinate)
            lastRecordedBreadcrumb = location
        }
    }
    
    public func enableReverseBreadcrumbs() {
        guard breadcrumbs.count >= 2 else { return }
        isReverseBreadcrumbActive = true
        let reversedCoords = breadcrumbs.reversed()
        self.routePolyline = MKPolyline(coordinates: Array(reversedCoords), count: breadcrumbs.count)
    }
    
    // MARK: - Search Autocomplete
    public func updateSearchQuery(_ query: String) {
        searchCompleter.queryFragment = query
    }
    
    public func selectSearchResult(_ completion: MKLocalSearchCompletion, from currentLoc: CLLocationCoordinate2D) {
        let searchRequest = MKLocalSearch.Request(completion: completion)
        let search = MKLocalSearch(request: searchRequest)
        search.start { [weak self] response, error in
            guard let self = self, let mapItem = response?.mapItems.first else { return }
            let coord = mapItem.placemark.coordinate
            let dest = NavDestination(name: completion.title, latitude: coord.latitude, longitude: coord.longitude)
            self.setDestination(dest, from: currentLoc)
        }
    }
}

// MARK: - MKLocalSearchCompleterDelegate
extension NavigationManager: MKLocalSearchCompleterDelegate {
    public func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        self.searchResults = completer.results
    }
    
    public func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        logger.error("Search completer failed: \(error.localizedDescription)")
    }
}
