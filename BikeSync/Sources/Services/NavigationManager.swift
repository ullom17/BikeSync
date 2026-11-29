import Foundation
import MapKit
import CoreLocation
import Combine
import OSLog

private let logger = Logger(subsystem: "com.bikesync.app", category: "NavigationManager")

public struct SearchSuggestionItem: Identifiable, Hashable {
    public let id = UUID()
    public let title: String
    public let subtitle: String
    public let completion: MKLocalSearchCompletion?
    public let directDestination: NavDestination?
}

public struct RouteStepItem: Identifiable {
    public let id = UUID()
    public let instructions: String
    public let distanceFeet: Double
    public let coordinate: CLLocationCoordinate2D
    
    public var formattedDistance: String {
        if distanceFeet < 1000 {
            return String(format: "%.0f ft", max(10, distanceFeet))
        } else {
            return String(format: "%.1f mi", distanceFeet / 5280.0)
        }
    }
}

public final class NavigationManager: NSObject, ObservableObject {
    @Published public var homeBase: NavDestination?
    @Published public var savedPlaces: [NavDestination] = []
    
    // Multi-Stop Ride Plan Support
    @Published public var ridePlanStops: [NavDestination] = []
    @Published public var activeStopIndex: Int = 0
    @Published public var currentDestination: NavDestination?
    @Published public var lastSyncedPlanAuthor: String?
    
    @Published public var activeRoute: MKRoute?
    @Published public var routeCoordinates: [CLLocationCoordinate2D] = []
    @Published public var upcomingLegsPreviewCoordinates: [CLLocationCoordinate2D] = []
    @Published public var routeSteps: [RouteStepItem] = []
    @Published public var nextStepInstruction: String?
    @Published public var nextStepDistance: String?
    @Published public var remainingDistanceMiles: Double?
    @Published public var estimatedTimeMinutes: Double?
    @Published public var isCalculatingRoute: Bool = false
    @Published public var searchErrorMessage: String?
    
    // Breadcrumbs for 100% offline retracing
    @Published public private(set) var breadcrumbs: [CLLocationCoordinate2D] = []
    @Published public var isReverseBreadcrumbActive: Bool = false
    
    // Search Autocomplete & Direct Results
    @Published public var suggestions: [SearchSuggestionItem] = []
    @Published public var isSearching: Bool = false
    
    private var searchCompleter = MKLocalSearchCompleter()
    private var currentSearch: MKLocalSearch?
    private let geocoder = CLGeocoder()
    
    private let homeDefaultsKey = "com.bikesync.homeBase.v2"
    private let savedPlacesKey = "com.bikesync.savedPlaces.v2"
    private var lastRecordedBreadcrumb: CLLocation?
    private var lastAnnouncedStepID: UUID?
    
    public var onSpeakTurnInstruction: ((String) -> Void)?
    
    public override init() {
        super.init()
        loadSavedHomeBase()
        loadSavedPlaces()
        searchCompleter.delegate = self
        searchCompleter.resultTypes = [.address, .pointOfInterest, .query]
    }
    
    // MARK: - Home Base Management (GPS or Any Street Address)
    public func setHomeBaseFromAddress(_ destination: NavDestination) {
        let home = NavDestination(
            name: "Home Base",
            subtitle: destination.subtitle.isEmpty ? destination.name : "\(destination.name) • \(destination.subtitle)",
            latitude: destination.latitude,
            longitude: destination.longitude,
            categoryIcon: "house.fill"
        )
        DispatchQueue.main.async {
            self.homeBase = home
        }
        persistHomeBase(home)
    }
    
    public func setHomeBase(to coordinate: CLLocationCoordinate2D, name: String = "Home Base", subtitle: String = "Saved GPS Location") {
        let dest = NavDestination(name: name, subtitle: subtitle, latitude: coordinate.latitude, longitude: coordinate.longitude, categoryIcon: "house.fill")
        DispatchQueue.main.async {
            self.homeBase = dest
        }
        persistHomeBase(dest)
        
        let loc = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        geocoder.reverseGeocodeLocation(loc) { [weak self] placemarks, _ in
            guard let self = self, let pm = placemarks?.first else { return }
            let street = [pm.subThoroughfare, pm.thoroughfare].compactMap { $0 }.joined(separator: " ")
            let city = pm.locality ?? ""
            let sub = [street, city].filter { !$0.isEmpty }.joined(separator: ", ")
            if !sub.isEmpty {
                let updated = NavDestination(name: "Home Base", subtitle: sub, latitude: coordinate.latitude, longitude: coordinate.longitude, categoryIcon: "house.fill")
                DispatchQueue.main.async {
                    self.homeBase = updated
                }
                self.persistHomeBase(updated)
            }
        }
    }
    
    public func clearHomeBase() {
        DispatchQueue.main.async {
            self.homeBase = nil
        }
        UserDefaults.standard.removeObject(forKey: homeDefaultsKey)
    }
    
    private func persistHomeBase(_ dest: NavDestination) {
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
    
    public func navigateToHome(from currentLoc: CLLocationCoordinate2D, completion: ((NavDestination) -> Void)? = nil) {
        guard let home = homeBase else { return }
        setDestination(home, from: currentLoc)
        completion?(home)
    }
    
    // MARK: - Saved / Favorite Places Management
    public func saveFavoritePlace(_ place: NavDestination) {
        DispatchQueue.main.async {
            if !self.savedPlaces.contains(where: { $0.id == place.id || ($0.name == place.name && abs($0.latitude - place.latitude) < 0.0005) }) {
                self.savedPlaces.insert(place, at: 0)
                self.persistSavedPlaces()
            }
        }
    }
    
    public func removeFavoritePlace(_ place: NavDestination) {
        DispatchQueue.main.async {
            self.savedPlaces.removeAll { $0.id == place.id }
            self.persistSavedPlaces()
        }
    }
    
    public func removeFavoritePlaces(at offsets: IndexSet) {
        savedPlaces.remove(atOffsets: offsets)
        persistSavedPlaces()
    }
    
    public func isFavoritePlace(_ place: NavDestination) -> Bool {
        savedPlaces.contains { $0.name == place.name && abs($0.latitude - place.latitude) < 0.0005 }
    }
    
    private func persistSavedPlaces() {
        if let encoded = try? JSONEncoder().encode(savedPlaces) {
            UserDefaults.standard.set(encoded, forKey: savedPlacesKey)
        }
    }
    
    private func loadSavedPlaces() {
        if let data = UserDefaults.standard.data(forKey: savedPlacesKey),
           let saved = try? JSONDecoder().decode([NavDestination].self, from: data) {
            self.savedPlaces = saved
        }
    }
    
    // MARK: - Multi-Stop Ride Plan Builder & Sync
    public func addStopToRidePlan(_ stop: NavDestination, from currentLoc: CLLocationCoordinate2D) {
        DispatchQueue.main.async {
            if self.ridePlanStops.isEmpty {
                if let existing = self.currentDestination {
                    self.ridePlanStops = [existing, stop]
                    self.activeStopIndex = 0
                } else {
                    self.ridePlanStops = [stop]
                    self.activeStopIndex = 0
                    self.currentDestination = stop
                    self.calculateRoute(from: currentLoc, to: stop.coordinate)
                }
            } else {
                self.ridePlanStops.append(stop)
            }
            self.rebuildUpcomingLegPreview(from: currentLoc)
        }
    }
    
    public func advanceToNextStop(from currentLoc: CLLocationCoordinate2D) {
        guard !ridePlanStops.isEmpty, (activeStopIndex + 1) < ridePlanStops.count else { return }
        activeStopIndex += 1
        let nextDest = ridePlanStops[activeStopIndex]
        currentDestination = nextDest
        calculateRoute(from: currentLoc, to: nextDest.coordinate)
        rebuildUpcomingLegPreview(from: currentLoc)
        onSpeakTurnInstruction?("Advancing to Stop \(activeStopIndex + 1): \(nextDest.name)")
    }
    
    public func removeStopFromRidePlan(at index: Int, from currentLoc: CLLocationCoordinate2D) {
        guard index >= 0 && index < ridePlanStops.count else { return }
        ridePlanStops.remove(at: index)
        if ridePlanStops.isEmpty {
            clearDestination()
        } else {
            activeStopIndex = min(activeStopIndex, ridePlanStops.count - 1)
            let active = ridePlanStops[activeStopIndex]
            currentDestination = active
            calculateRoute(from: currentLoc, to: active.coordinate)
            rebuildUpcomingLegPreview(from: currentLoc)
        }
    }
    
    public func applySharedRidePlan(_ plan: SharedRidePlan, from currentLoc: CLLocationCoordinate2D) {
        DispatchQueue.main.async {
            guard !plan.stops.isEmpty else {
                self.clearDestination()
                return
            }
            self.lastSyncedPlanAuthor = plan.senderName
            self.ridePlanStops = plan.stops
            self.activeStopIndex = min(max(0, plan.activeStopIndex), plan.stops.count - 1)
            let target = plan.stops[self.activeStopIndex]
            self.currentDestination = target
            self.isReverseBreadcrumbActive = false
            self.calculateRoute(from: currentLoc, to: target.coordinate)
            self.rebuildUpcomingLegPreview(from: currentLoc)
        }
    }
    
    private func rebuildUpcomingLegPreview(from currentLoc: CLLocationCoordinate2D) {
        guard ridePlanStops.count > 1, activeStopIndex < ridePlanStops.count else {
            upcomingLegsPreviewCoordinates = []
            return
        }
        var coords: [CLLocationCoordinate2D] = []
        for idx in activeStopIndex..<ridePlanStops.count {
            coords.append(ridePlanStops[idx].coordinate)
        }
        upcomingLegsPreviewCoordinates = coords
    }
    
    // MARK: - Pin Drop on Map
    public func dropPin(at coordinate: CLLocationCoordinate2D, from startCoord: CLLocationCoordinate2D, addToPlan: Bool = false, completion: @escaping (NavDestination) -> Void) {
        let initialDest = NavDestination(
            name: "Dropped Pin",
            subtitle: String(format: "%.4f, %.4f", coordinate.latitude, coordinate.longitude),
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )
        if addToPlan {
            addStopToRidePlan(initialDest, from: startCoord)
        } else {
            setDestination(initialDest, from: startCoord)
        }
        completion(initialDest)
        
        let loc = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        geocoder.reverseGeocodeLocation(loc) { [weak self] placemarks, _ in
            guard let self = self, let pm = placemarks?.first else { return }
            let title = pm.name ?? pm.thoroughfare ?? "Dropped Pin"
            let city = pm.locality ?? ""
            let updated = NavDestination(name: title, subtitle: city, latitude: coordinate.latitude, longitude: coordinate.longitude)
            DispatchQueue.main.async {
                if self.currentDestination?.latitude == coordinate.latitude {
                    self.currentDestination = updated
                }
                if let idx = self.ridePlanStops.firstIndex(where: { abs($0.latitude - coordinate.latitude) < 0.0001 }) {
                    self.ridePlanStops[idx] = updated
                }
                completion(updated)
            }
        }
    }
    
    // MARK: - Destination & Routing
    public func setDestination(_ destination: NavDestination, from currentLoc: CLLocationCoordinate2D) {
        DispatchQueue.main.async {
            self.ridePlanStops = [destination]
            self.activeStopIndex = 0
            self.upcomingLegsPreviewCoordinates = []
            self.currentDestination = destination
            self.isReverseBreadcrumbActive = false
            self.searchErrorMessage = nil
        }
        calculateRoute(from: currentLoc, to: destination.coordinate)
    }
    
    public func clearDestination() {
        DispatchQueue.main.async {
            self.ridePlanStops = []
            self.activeStopIndex = 0
            self.upcomingLegsPreviewCoordinates = []
            self.currentDestination = nil
            self.lastSyncedPlanAuthor = nil
            self.activeRoute = nil
            self.routeCoordinates = []
            self.routeSteps = []
            self.nextStepInstruction = nil
            self.nextStepDistance = nil
            self.remainingDistanceMiles = nil
            self.estimatedTimeMinutes = nil
            self.isReverseBreadcrumbActive = false
            self.isCalculatingRoute = false
        }
    }
    
    public func calculateRoute(from start: CLLocationCoordinate2D, to end: CLLocationCoordinate2D) {
        DispatchQueue.main.async {
            self.isCalculatingRoute = true
        }
        
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: start))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: end))
        request.transportType = .walking
        
        let directions = MKDirections(request: request)
        directions.calculate { [weak self] response, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isCalculatingRoute = false
                
                if let route = response?.routes.first {
                    self.activeRoute = route
                    self.routeCoordinates = route.polyline.coordinates
                    let miles = route.distance * 0.000621371
                    self.remainingDistanceMiles = miles
                    self.estimatedTimeMinutes = max(1, (miles / 12.0) * 60.0)
                    
                    let steps = route.steps.filter { !$0.instructions.isEmpty }.map { step in
                        RouteStepItem(
                            instructions: step.instructions,
                            distanceFeet: step.distance * 3.28084,
                            coordinate: step.polyline.coordinate
                        )
                    }
                    self.routeSteps = steps
                    if let first = steps.first {
                        self.nextStepInstruction = first.instructions
                        self.nextStepDistance = first.formattedDistance
                    } else {
                        self.nextStepInstruction = "Follow route to \(self.currentDestination?.name ?? "destination")"
                        self.nextStepDistance = String(format: "%.1f mi", miles)
                    }
                } else {
                    logger.info("Online route unavailable; falling back to direct vector compass line.")
                    self.routeCoordinates = [start, end]
                    let loc1 = CLLocation(latitude: start.latitude, longitude: start.longitude)
                    let loc2 = CLLocation(latitude: end.latitude, longitude: end.longitude)
                    let miles = loc1.distance(from: loc2) * 0.000621371
                    self.remainingDistanceMiles = miles
                    self.estimatedTimeMinutes = max(1, (miles / 12.0) * 60.0)
                    self.nextStepInstruction = "Direct Compass Heading to \(self.currentDestination?.name ?? "Target")"
                    self.nextStepDistance = String(format: "%.1f mi", miles)
                }
            }
        }
    }
    
    public func updateLiveNavigationProgress(userLocation: CLLocation) {
        guard let dest = currentDestination else { return }
        let destLoc = CLLocation(latitude: dest.latitude, longitude: dest.longitude)
        let directMeters = userLocation.distance(from: destLoc)
        let directFeet = directMeters * 3.28084
        
        // Auto-advance to next stop if multi-stop plan is active and rider arrives within 100 feet
        if directFeet < 100 && ridePlanStops.count > 1 && (activeStopIndex + 1) < ridePlanStops.count {
            advanceToNextStop(from: userLocation.coordinate)
            return
        }
        
        if routeSteps.isEmpty {
            let miles = directMeters * 0.000621371
            remainingDistanceMiles = miles
            estimatedTimeMinutes = max(1, (miles / 12.0) * 60.0)
            return
        }
        
        if let firstStep = routeSteps.first {
            let stepLoc = CLLocation(latitude: firstStep.coordinate.latitude, longitude: firstStep.coordinate.longitude)
            let distToStepFeet = userLocation.distance(from: stepLoc) * 3.28084
            
            if distToStepFeet < 250 && lastAnnouncedStepID != firstStep.id {
                lastAnnouncedStepID = firstStep.id
                onSpeakTurnInstruction?("In \(Int(max(20, distToStepFeet))) feet, \(firstStep.instructions)")
            }
            
            if distToStepFeet < 55 && routeSteps.count > 1 {
                routeSteps.removeFirst()
            }
            
            if let currentStep = routeSteps.first {
                let sLoc = CLLocation(latitude: currentStep.coordinate.latitude, longitude: currentStep.coordinate.longitude)
                let dFeet = userLocation.distance(from: sLoc) * 3.28084
                nextStepInstruction = currentStep.instructions
                nextStepDistance = dFeet < 1000 ? String(format: "%.0f ft", max(10, dFeet)) : String(format: "%.1f mi", dFeet / 5280.0)
            }
        }
    }
    
    // MARK: - Breadcrumb Offline Retrace
    public func recordBreadcrumb(_ location: CLLocation) {
        if let last = lastRecordedBreadcrumb {
            if location.distance(from: last) >= 8.0 {
                breadcrumbs.append(location.coordinate)
                lastRecordedBreadcrumb = location
            }
        } else {
            breadcrumbs.append(location.coordinate)
            lastRecordedBreadcrumb = location
        }
    }
    
    public func clearBreadcrumbs() {
        breadcrumbs.removeAll()
        lastRecordedBreadcrumb = nil
    }
    
    public func enableReverseBreadcrumbs() {
        guard breadcrumbs.count >= 2 else {
            DispatchQueue.main.async {
                self.nextStepInstruction = "Ride further to record a breadcrumb trail"
            }
            return
        }
        DispatchQueue.main.async {
            self.isReverseBreadcrumbActive = true
            self.routeCoordinates = Array(self.breadcrumbs.reversed())
            if let startCoord = self.breadcrumbs.first {
                self.currentDestination = NavDestination(
                    name: "Ride Start (Breadcrumb Retrace)",
                    subtitle: "Following your tire tracks back",
                    latitude: startCoord.latitude,
                    longitude: startCoord.longitude
                )
            }
            self.nextStepInstruction = "Retracing your exact tire tracks back to start"
            self.nextStepDistance = "\(self.breadcrumbs.count) pts"
        }
    }
    
    // MARK: - Search Autocomplete & Direct Enter-Key Search
    public func updateSearchQuery(_ query: String, near center: CLLocationCoordinate2D) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            DispatchQueue.main.async {
                self.suggestions = []
                self.isSearching = false
                self.searchErrorMessage = nil
            }
            return
        }
        
        searchCompleter.region = MKCoordinateRegion(
            center: center,
            latitudinalMeters: 50000,
            longitudinalMeters: 50000
        )
        searchCompleter.queryFragment = trimmed
    }
    
    public func performDirectSearch(query: String, near center: CLLocationCoordinate2D, autoSelectFirst: Bool = false, onSelected: ((NavDestination) -> Void)? = nil) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        
        currentSearch?.cancel()
        DispatchQueue.main.async {
            self.isSearching = true
            self.searchErrorMessage = nil
        }
        
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = trimmed
        request.region = MKCoordinateRegion(
            center: center,
            latitudinalMeters: 80000,
            longitudinalMeters: 80000
        )
        
        let search = MKLocalSearch(request: request)
        self.currentSearch = search
        
        search.start { [weak self] response, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isSearching = false
                
                if let items = response?.mapItems, !items.isEmpty {
                    let directSuggestions: [SearchSuggestionItem] = items.map { item in
                        let name = item.name ?? trimmed
                        let pm = item.placemark
                        let street = [pm.subThoroughfare, pm.thoroughfare].compactMap { $0 }.joined(separator: " ")
                        let cityState = [pm.locality, pm.administrativeArea].compactMap { $0 }.joined(separator: ", ")
                        let sub = [street, cityState].filter { !$0.isEmpty }.joined(separator: " • ")
                        
                        let dest = NavDestination(
                            name: name,
                            subtitle: sub.isEmpty ? "Pinned Location" : sub,
                            latitude: pm.coordinate.latitude,
                            longitude: pm.coordinate.longitude
                        )
                        return SearchSuggestionItem(
                            title: name,
                            subtitle: dest.subtitle,
                            completion: nil,
                            directDestination: dest
                        )
                    }
                    self.suggestions = directSuggestions
                    
                    if autoSelectFirst, let firstDest = directSuggestions.first?.directDestination {
                        onSelected?(firstDest)
                    }
                } else {
                    self.searchErrorMessage = "No matching locations found for \"\(trimmed)\"."
                }
            }
        }
    }
    
    public func resolveSuggestionToDestination(_ item: SearchSuggestionItem, completion: @escaping (NavDestination) -> Void) {
        if let direct = item.directDestination {
            completion(direct)
            return
        }
        
        guard let searchCompletion = item.completion else { return }
        DispatchQueue.main.async {
            self.isSearching = true
        }
        
        let searchRequest = MKLocalSearch.Request(completion: searchCompletion)
        let search = MKLocalSearch(request: searchRequest)
        search.start { [weak self] response, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isSearching = false
                
                guard let mapItem = response?.mapItems.first else {
                    self.searchErrorMessage = "Could not resolve address coordinates."
                    return
                }
                let coord = mapItem.placemark.coordinate
                let dest = NavDestination(
                    name: searchCompletion.title,
                    subtitle: searchCompletion.subtitle,
                    latitude: coord.latitude,
                    longitude: coord.longitude
                )
                completion(dest)
            }
        }
    }
    
    public func selectSuggestion(_ item: SearchSuggestionItem, from currentLoc: CLLocationCoordinate2D, addToPlan: Bool = false, completion: @escaping (NavDestination) -> Void) {
        resolveSuggestionToDestination(item) { [weak self] dest in
            if addToPlan {
                self?.addStopToRidePlan(dest, from: currentLoc)
            } else {
                self?.setDestination(dest, from: currentLoc)
            }
            completion(dest)
        }
    }
}

// MARK: - MKLocalSearchCompleterDelegate
extension NavigationManager: MKLocalSearchCompleterDelegate {
    public func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let items = completer.results.map { res in
            SearchSuggestionItem(
                title: res.title,
                subtitle: res.subtitle,
                completion: res,
                directDestination: nil
            )
        }
        DispatchQueue.main.async {
            self.suggestions = items
        }
    }
    
    public func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        logger.error("Search completer error: \(error.localizedDescription)")
    }
}

// MARK: - MKPolyline Coordinate Helper
extension MKPolyline {
    var coordinates: [CLLocationCoordinate2D] {
        var coords = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: pointCount)
        getCoordinates(&coords, range: NSRange(location: 0, length: pointCount))
        return coords
    }
}
