import SwiftUI
import MapKit

// MARK: - Brand Palette for iPhone 17 Pro Super Retina XDR
private enum CockpitTheme {
    static let neonCyan = Color(red: 0.0, green: 0.88, blue: 1.0)
    static let neonGreen = Color(red: 0.05, green: 0.92, blue: 0.52)
    static let neonCoral = Color(red: 1.0, green: 0.25, blue: 0.42)
    static let neonAmber = Color(red: 1.0, green: 0.75, blue: 0.10)
    static let deepGlass = Color(red: 0.05, green: 0.07, blue: 0.11).opacity(0.80)
    static let cardBorder = LinearGradient(
        colors: [Color.white.opacity(0.24), Color.white.opacity(0.05)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

public struct MainDashboardView: View {
    @StateObject private var vm = BikeSyncViewModel()
    
    public init() {}
    
    private var activeMapStyle: MapStyle {
        switch vm.settings.mapStyle {
        case .standard:
            return .standard(elevation: .flat, emphasis: .automatic, pointsOfInterest: .including([.park, .restroom, .cafe]))
        case .hybrid:
            return .hybrid(elevation: .flat, pointsOfInterest: .including([.park, .restroom, .cafe]))
        case .satellite:
            return .imagery(elevation: .flat)
        }
    }
    
    public var body: some View {
        ZStack {
            // 1. INTERACTIVE FULL-SCREEN MAP WITH PIN-DROP READER
            MapReader { proxy in
                Map(position: $vm.mapPosition) {
                    UserAnnotation()
                    
                    // Live Bike-to-Bike Dashed Tether Line Connecting Both Cyclists
                    if vm.bikeToBikeTetherCoordinates.count == 2 {
                        MapPolyline(coordinates: vm.bikeToBikeTetherCoordinates)
                            .stroke(
                                vm.isPartnerExceedingDistanceAlert ? CockpitTheme.neonCoral : CockpitTheme.neonGreen,
                                style: StrokeStyle(lineWidth: 3.5, lineCap: .round, dash: [7, 7])
                            )
                    }
                    
                    // Midpoint Distance Pill on the Tether Line
                    if let midCoord = vm.bikeToBikeMidpoint, vm.radioManager.isPaired {
                        Annotation("", coordinate: midCoord) {
                            Text(vm.distanceStringToPartner)
                                .font(.system(size: 10, weight: .black, design: .rounded))
                                .foregroundColor(.black)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule()
                                        .fill(vm.isPartnerExceedingDistanceAlert ? CockpitTheme.neonCoral : CockpitTheme.neonGreen)
                                        .shadow(radius: 3)
                                )
                        }
                    }
                    
                    // Breadcrumb History Trail
                    if vm.navManager.breadcrumbs.count >= 2 {
                        MapPolyline(coordinates: vm.navManager.breadcrumbs)
                            .stroke(CockpitTheme.neonAmber.opacity(0.55), style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [6, 6]))
                    }
                    
                    // Multi-Stop Upcoming Legs Preview Polyline
                    if vm.navManager.upcomingLegsPreviewCoordinates.count >= 2 {
                        MapPolyline(coordinates: vm.navManager.upcomingLegsPreviewCoordinates)
                            .stroke(CockpitTheme.neonCyan.opacity(0.45), style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [10, 8]))
                    }
                    
                    // Active Route or Reverse Breadcrumb Polyline
                    if vm.navManager.routeCoordinates.count >= 2 {
                        MapPolyline(coordinates: vm.navManager.routeCoordinates)
                            .stroke(
                                vm.navManager.isReverseBreadcrumbActive ? CockpitTheme.neonAmber : CockpitTheme.neonCyan,
                                style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round)
                            )
                    }
                    
                    // Home Base Annotation
                    if let home = vm.navManager.homeBase {
                        Annotation("Home Base", coordinate: home.coordinate) {
                            HomeBaseMapMarker()
                        }
                    }
                    
                    // Saved Favorite Places Annotations
                    ForEach(vm.navManager.savedPlaces) { place in
                        Annotation(place.name, coordinate: place.coordinate) {
                            SavedPlaceMapMarker(name: place.name)
                        }
                    }
                    
                    // Multi-Stop Ride Plan Numbered Markers (or Single Destination Pin)
                    if vm.navManager.ridePlanStops.count > 1 {
                        ForEach(Array(vm.navManager.ridePlanStops.enumerated()), id: \.element.id) { idx, stop in
                            Annotation(stop.name, coordinate: stop.coordinate) {
                                RidePlanStopMapMarker(
                                    stopNumber: idx + 1,
                                    name: stop.name,
                                    isCurrentTarget: idx == vm.navManager.activeStopIndex,
                                    isCompleted: idx < vm.navManager.activeStopIndex
                                )
                            }
                        }
                    } else if let dest = vm.navManager.currentDestination {
                        Annotation(dest.name, coordinate: dest.coordinate) {
                            DestinationMapMarker(name: dest.name)
                        }
                    }
                    
                    // Active Partner or Last Known Position (Throttled 1 Hz DGPS-Corrected Coordinate)
                    if let partnerCoord = vm.displayedPartnerCoordinate, vm.radioManager.isPaired {
                        Annotation(vm.displayedPartnerName, coordinate: partnerCoord) {
                            PartnerMapMarker(
                                name: vm.displayedPartnerName,
                                speedMph: vm.displayedPartnerSpeedMph,
                                isTalking: vm.displayedPartnerIsTalking,
                                isSignalLost: false
                            )
                        }
                    } else if let lastCoord = vm.radioManager.lastKnownPartnerCoordinate {
                        Annotation("Last Seen", coordinate: lastCoord) {
                            PartnerMapMarker(
                                name: "Last Seen",
                                speedMph: 0,
                                isTalking: false,
                                isSignalLost: true
                            )
                        }
                    }
                }
                .mapStyle(activeMapStyle)
                .mapControls {
                    MapScaleView()
                }
                .simultaneousGesture(
                    SpatialTapGesture()
                        .onEnded { event in
                            guard vm.isDropPinModeActive else { return }
                            if let coord = proxy.convert(event.location, from: .local) {
                                vm.handleMapTapForPinDrop(at: coord)
                            }
                        }
                )
            }
            .ignoresSafeArea()
            
            // 2. FLOATING RIGHT-SIDE MAP ACTION DOCK
            HStack {
                Spacer()
                rightActionDock
                    .padding(.trailing, 12)
            }
            
            // 3. TOP & BOTTOM COCKPIT OVERLAYS
            VStack(spacing: 8) {
                topCockpitStack
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                
                if let toast = vm.toastBannerMessage {
                    toastPill(text: toast)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                
                if vm.isDropPinModeActive {
                    dropPinInstructionBanner
                        .padding(.horizontal, 12)
                        .transition(.scale.combined(with: .opacity))
                }
                
                Spacer(minLength: 0)
                
                bottomControlDeck
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            }
        }
        .sheet(isPresented: $vm.isSearchSheetPresented) {
            DestinationSearchSheet(vm: vm)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $vm.isPairingSheetPresented) {
            PairingAndAudioSheet(
                vm: vm,
                radioManager: vm.radioManager,
                audioManager: vm.audioManager
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $vm.isSettingsSheetPresented) {
            SettingsAndGarageSheet(
                vm: vm,
                radioManager: vm.radioManager,
                audioManager: vm.audioManager,
                metricsManager: vm.metricsManager
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $vm.isLogbookSheetPresented) {
            RideLogbookSheet(
                vm: vm,
                metricsManager: vm.metricsManager
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $vm.isRouteStepsSheetPresented) {
            RouteStepsListSheet(vm: vm)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $vm.metricsManager.lastRideSummary) { summary in
            RideSummarySheet(
                summary: summary,
                onOpenLogbook: {
                    vm.metricsManager.lastRideSummary = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        vm.isLogbookSheetPresented = true
                    }
                },
                onDismiss: {
                    vm.metricsManager.lastRideSummary = nil
                }
            )
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
    }
    
    // MARK: - Top Cockpit Stack
    private var topCockpitStack: some View {
        VStack(spacing: 8) {
            // Turn-by-Turn Navigation Banner (Visible when navigating)
            if let dest = vm.navManager.currentDestination {
                turnByTurnBanner(destination: dest)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            
            // Primary Speedometer & Partner Selector Row (Isolated Subviews for 120Hz Map Stability)
            HStack(spacing: 8) {
                IsolatedSpeedometerCard(
                    locationManager: vm.locationManager,
                    settings: vm.settings
                ) {
                    vm.isSettingsSheetPresented = true
                }
                partnerRadarCard
            }
            
            // 4-Metric Cycling Computer Strip (Isolated Subview so 1Hz timer never redraws Map)
            Button(action: {
                vm.isLogbookSheetPresented = true
            }) {
                IsolatedRideComputerStrip(metricsManager: vm.metricsManager)
            }
            .buttonStyle(.plain)
            
            // Live Weather, Headwind/Tailwind & Sunset Countdown Strip (Individually Toggleable)
            if vm.settings.showSunsetCountdown || vm.settings.showWeatherTemperature || vm.settings.showWindHeadwindIndicator {
                IsolatedWeatherAndSunsetStrip(
                    weatherManager: vm.weatherManager,
                    settings: vm.settings
                )
            }
            
            // Live Elevation Profile Sparkline Strip (Visible during active ride when enabled)
            if vm.settings.showLiveGradeAndElevationChart {
                IsolatedElevationSparklineStrip(
                    metricsManager: vm.metricsManager,
                    locationManager: vm.locationManager
                )
            }
        }
    }
    
    // MARK: - Turn-by-Turn & Multi-Stop Ride Plan Banner
    private func turnByTurnBanner(destination: NavDestination) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Button(action: {
                    vm.isRouteStepsSheetPresented = true
                }) {
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(vm.navManager.isReverseBreadcrumbActive ? CockpitTheme.neonAmber.opacity(0.22) : CockpitTheme.neonCyan.opacity(0.22))
                                .frame(width: 42, height: 42)
                            
                            Image(systemName: vm.navManager.isReverseBreadcrumbActive ? "arrow.uturn.backward" : "location.north.line.fill")
                                .font(.system(size: 19, weight: .bold))
                                .foregroundColor(vm.navManager.isReverseBreadcrumbActive ? CockpitTheme.neonAmber : CockpitTheme.neonCyan)
                        }
                        
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                if vm.navManager.ridePlanStops.count > 1 {
                                    Text("STOP \(vm.navManager.activeStopIndex + 1)/\(vm.navManager.ridePlanStops.count)")
                                        .font(.system(size: 10, weight: .black, design: .rounded))
                                        .foregroundColor(.black)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(CockpitTheme.neonAmber))
                                }
                                if let stepDist = vm.navManager.nextStepDistance {
                                    Text(stepDist)
                                        .font(.system(size: 13, weight: .black, design: .rounded))
                                        .foregroundColor(CockpitTheme.neonCyan)
                                }
                                Text("•")
                                    .foregroundColor(.secondary)
                                Text(destination.name)
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                            }
                            
                            Text(vm.navManager.nextStepInstruction ?? "Calculating cycling route...")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(.white.opacity(0.8))
                                .lineLimit(1)
                        }
                        
                        Spacer(minLength: 2)
                        
                        if let remMiles = vm.navManager.remainingDistanceMiles {
                            VStack(alignment: .trailing, spacing: 1) {
                                Text(String(format: "%.1f mi", remMiles))
                                    .font(.system(size: 12, weight: .heavy, design: .rounded))
                                    .foregroundColor(.white)
                                if let eta = vm.navManager.estimatedTimeMinutes {
                                    Text(String(format: "%.0f min", eta))
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundColor(.white.opacity(0.65))
                                }
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
                
                // Share Ride Plan with Partner Button
                Button(action: {
                    if vm.radioManager.isPaired {
                        vm.shareCurrentRidePlanWithPartner()
                    } else {
                        vm.isPairingSheetPresented = true
                    }
                }) {
                    Image(systemName: "paperplane.circle.fill")
                        .font(.system(size: 22))
                        .foregroundColor(CockpitTheme.neonGreen)
                }
                
                // Next Stop Button (when on a Multi-Stop Ride Plan)
                if vm.navManager.ridePlanStops.count > 1 && (vm.navManager.activeStopIndex + 1) < vm.navManager.ridePlanStops.count {
                    Button(action: {
                        vm.advanceToNextRidePlanStop()
                    }) {
                        Image(systemName: "forward.end.circle.fill")
                            .font(.system(size: 22))
                            .foregroundColor(CockpitTheme.neonAmber)
                    }
                }
                
                Button(action: {
                    vm.clearDestinationAndSync()
                }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 21))
                        .foregroundColor(.white.opacity(0.6))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(glassCardBackground(cornerRadius: 18))
    }
    
    // MARK: - Speedometer Card
    private var speedometerCard: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(String(format: "%.1f", vm.locationManager.currentSpeedMph))
                        .font(.system(size: 30, weight: .black, design: .rounded))
                        .foregroundColor(.white)
                        .contentTransition(.numericText())
                    
                    Text("MPH")
                        .font(.system(size: 10, weight: .heavy, design: .rounded))
                        .foregroundColor(CockpitTheme.neonCyan)
                }
                
                HStack(spacing: 6) {
                    Label(vm.locationManager.cardinalHeading, systemImage: "safari.fill")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundColor(.white.opacity(0.75))
                    
                    Text(String(format: "%.0f ft", vm.locationManager.currentAltitudeFeet))
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.55))
                }
            }
            
            Spacer(minLength: 2)
            
            // Quick Settings / Garage Gear Button right in the top cockpit
            Button(action: {
                vm.isSettingsSheetPresented = true
            }) {
                VStack(spacing: 2) {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(CockpitTheme.neonCyan)
                    Text("Setup")
                        .font(.system(size: 8, weight: .bold, design: .rounded))
                        .foregroundColor(.white.opacity(0.7))
                }
                .frame(width: 38, height: 42)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(glassCardBackground(cornerRadius: 20))
    }
    
    // MARK: - Partner Radar & Pairing Card
    private var partnerRadarCard: some View {
        Button(action: {
            vm.isPairingSheetPresented = true
        }) {
            HStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(
                            vm.isPartnerExceedingDistanceAlert
                            ? CockpitTheme.neonCoral.opacity(0.28)
                            : (vm.radioManager.isPaired
                               ? CockpitTheme.neonGreen.opacity(0.2)
                               : (vm.radioManager.discoveredRiders.isEmpty ? Color.white.opacity(0.1) : CockpitTheme.neonCyan.opacity(0.22)))
                        )
                        .frame(width: 40, height: 40)
                    
                    if vm.radioManager.isPaired {
                        Image(systemName: "location.north.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(vm.isPartnerExceedingDistanceAlert ? CockpitTheme.neonCoral : CockpitTheme.neonGreen)
                            .rotationEffect(.degrees(vm.relativeArrowRotation))
                    } else {
                        Image(systemName: "person.2.wave.2.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(vm.radioManager.discoveredRiders.isEmpty ? CockpitTheme.neonCyan : CockpitTheme.neonGreen)
                    }
                }
                
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(
                                vm.isPartnerExceedingDistanceAlert
                                ? CockpitTheme.neonCoral
                                : (vm.radioManager.isPaired ? CockpitTheme.neonGreen : (vm.radioManager.discoveredRiders.isEmpty ? CockpitTheme.neonCyan : CockpitTheme.neonGreen))
                            )
                            .frame(width: 7, height: 7)
                        
                        Text(vm.distanceStringToPartner)
                            .font(.system(size: 14, weight: .heavy, design: .rounded))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        
                        if let batt = vm.displayedPartnerBatteryPercent, vm.radioManager.isPaired {
                            Text("\(batt)%")
                                .font(.system(size: 9, weight: .black, design: .rounded))
                                .foregroundColor(batt <= 20 ? CockpitTheme.neonCoral : CockpitTheme.neonGreen)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color.white.opacity(0.12)))
                        }
                    }
                    
                    Text(vm.partnerRelativePosition)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(vm.radioManager.isPaired ? CockpitTheme.neonGreen : .white.opacity(0.65))
                        .lineLimit(1)
                }
                
                Spacer(minLength: 0)
                
                if vm.radioManager.isPaired {
                    HStack(spacing: 4) {
                        // 1-Tap Side-by-Side Zero Calibration Button
                        Button(action: {
                            vm.calibrateSideBySideZeroDistance()
                        }) {
                            Text("0ft")
                                .font(.system(size: 10, weight: .black, design: .rounded))
                                .foregroundColor(CockpitTheme.neonCyan)
                                .frame(width: 28, height: 34)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.1)))
                        }
                        .buttonStyle(.plain)
                        
                        // Frame Both Bikes on Map Button
                        Button(action: {
                            vm.frameBothRidersOnMap()
                        }) {
                            Image(systemName: "arrow.up.left.and.down.right.magnifyingglass")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(CockpitTheme.neonGreen)
                                .frame(width: 28, height: 34)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.1)))
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white.opacity(0.4))
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(glassCardBackground(cornerRadius: 20))
        }
        .buttonStyle(.plain)
    }
    
    // MARK: - 4-Metric Cycling Computer Strip
    private var rideComputerStrip: some View {
        HStack(spacing: 0) {
            computerCell(
                label: "DISTANCE",
                value: String(format: "%.2f", vm.metricsManager.totalDistanceMiles),
                unit: "MI"
            )
            
            stripDivider
            
            computerCell(
                label: vm.metricsManager.isAutoPaused ? "AUTO-PAUSE" : (vm.metricsManager.isPaused ? "PAUSED" : "RIDE TIME"),
                value: vm.metricsManager.formattedMovingTime,
                unit: "",
                highlightColor: (vm.metricsManager.isAutoPaused || vm.metricsManager.isPaused) ? CockpitTheme.neonAmber : .white
            )
            
            stripDivider
            
            computerCell(
                label: "AVG / MAX",
                value: String(format: "%.1f / %.0f", vm.metricsManager.averageSpeedMph, vm.metricsManager.maxSpeedMph),
                unit: "MPH"
            )
            
            stripDivider
            
            computerCell(
                label: "LOGBOOK",
                value: "\(vm.metricsManager.rideHistory.count)",
                unit: "RIDES",
                highlightColor: CockpitTheme.neonCyan
            )
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .background(glassCardBackground(cornerRadius: 16))
    }
    
    private var stripDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.12))
            .frame(width: 1, height: 22)
    }
    
    private func computerCell(label: String, value: String, unit: String, highlightColor: Color = .white) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.system(size: 9, weight: .heavy, design: .rounded))
                .foregroundColor(highlightColor == .white ? .white.opacity(0.55) : highlightColor)
            
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 13, weight: .heavy, design: .rounded))
                    .foregroundColor(highlightColor)
                    .contentTransition(.numericText())
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 8, weight: .bold, design: .rounded))
                        .foregroundColor(.white.opacity(0.55))
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
    
    // MARK: - Right-Side Floating Map Action Dock
    private var rightActionDock: some View {
        VStack(spacing: 8) {
            // 1. Settings & Maintenance Garage
            floatingDockButton(icon: "gearshape.fill", label: "Settings", tint: CockpitTheme.neonCyan) {
                vm.isSettingsSheetPresented = true
            }
            
            // 2. Partner Management
            floatingDockButton(
                icon: "person.2.fill",
                label: "Partners",
                tint: vm.radioManager.isPaired ? CockpitTheme.neonGreen : .white
            ) {
                vm.isPairingSheetPresented = true
            }
            
            // 3. Home Base (Tap to Route or Set; Long-press to Change Home Address)
            Button(action: {
                if vm.navManager.homeBase != nil {
                    vm.navigateHome()
                } else {
                    vm.isSettingsSheetPresented = true
                }
            }) {
                VStack(spacing: 2) {
                    Image(systemName: vm.navManager.homeBase != nil ? "house.fill" : "house.badge.plus")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(CockpitTheme.neonAmber)
                    Text("Home")
                        .font(.system(size: 8, weight: .bold, design: .rounded))
                        .foregroundColor(.white.opacity(0.75))
                }
                .frame(width: 42, height: 42)
            }
            .contextMenu {
                Button {
                    vm.isSettingsSheetPresented = true
                } label: {
                    Label("Edit Home Street Address...", systemImage: "pencil")
                }
                Button {
                    vm.setHomeBaseAsCurrentLocation()
                } label: {
                    Label("Use Current GPS as Home Base", systemImage: "location.fill")
                }
                if vm.navManager.homeBase != nil {
                    Button {
                        vm.navigateHome()
                    } label: {
                        Label("Route to Home Base Now", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                    }
                }
            }
            
            // 4. Interactive Pin Drop
            floatingDockButton(
                icon: vm.isDropPinModeActive ? "mappin.slash" : "mappin.and.ellipse",
                label: "Pin",
                tint: vm.isDropPinModeActive ? CockpitTheme.neonCoral : .white,
                isActive: vm.isDropPinModeActive
            ) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
                    vm.isDropPinModeActive.toggle()
                }
            }
            
            // 5. Map Style Layer (Standard / Satellite Hybrid / Satellite)
            floatingDockButton(
                icon: vm.settings.mapStyle.icon,
                label: "Map",
                tint: vm.settings.mapStyle == .standard ? .white : CockpitTheme.neonAmber
            ) {
                vm.cycleMapStyle()
            }
            
            // 6. 3D Heading Follow vs North-Up
            floatingDockButton(
                icon: vm.settings.followHeadingMode ? "location.north.line.fill" : "location.fill",
                label: vm.settings.followHeadingMode ? "3D Track" : "Center",
                tint: CockpitTheme.neonCyan,
                isActive: vm.settings.followHeadingMode
            ) {
                vm.toggleHeadingFollowMode()
            }
            
            // 7. Quick Partner Alert Bell Menu
            Menu {
                ForEach(QuickAlertPing.allCases) { ping in
                    Button {
                        vm.sendQuickPingToPartner(ping)
                    } label: {
                        Label(ping.rawValue, systemImage: ping.icon)
                    }
                }
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "bell.and.waves.left.and.right.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(CockpitTheme.neonAmber)
                    Text("Alert")
                        .font(.system(size: 8, weight: .bold, design: .rounded))
                        .foregroundColor(.white.opacity(0.75))
                }
                .frame(width: 42, height: 42)
            }
        }
        .padding(5)
        .background(glassCardBackground(cornerRadius: 22))
    }
    
    private func floatingDockButton(icon: String, label: String, tint: Color, isActive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(isActive ? .black : tint)
                Text(label)
                    .font(.system(size: 8, weight: .bold, design: .rounded))
                    .foregroundColor(isActive ? .black.opacity(0.8) : .white.opacity(0.75))
            }
            .frame(width: 42, height: 42)
            .background(
                Circle()
                    .fill(isActive ? tint : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }
    
    // MARK: - Bottom Control Deck
    private var bottomControlDeck: some View {
        VStack(spacing: 8) {
            // Quick Search, Saved Places & Home Base Pill Bar
            HStack(spacing: 8) {
                Button(action: {
                    vm.isSearchSheetPresented = true
                }) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(CockpitTheme.neonCyan)
                        
                        Text(vm.navManager.currentDestination?.name ?? "Where to? Search address, trail, or saved...")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(vm.navManager.currentDestination != nil ? .white : .white.opacity(0.7))
                            .lineLimit(1)
                        
                        Spacer(minLength: 2)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                
                if vm.navManager.homeBase != nil {
                    Button(action: {
                        vm.navigateHome()
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: "house.fill")
                            Text("Home")
                        }
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(CockpitTheme.neonAmber))
                    }
                    .buttonStyle(.plain)
                } else {
                    Button(action: {
                        vm.isSettingsSheetPresented = true
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: "house.badge.plus")
                            Text("Set Home")
                        }
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(CockpitTheme.neonAmber)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().stroke(CockpitTheme.neonAmber.opacity(0.6), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(glassCardBackground(cornerRadius: 18))
            
            // Main Action & Intercom Deck (Isolated Subview so 10Hz Audio Spectrum never redraws Map!)
            IsolatedBottomIntercomDeck(
                audioManager: vm.audioManager,
                metricsManager: vm.metricsManager,
                radioManager: vm.radioManager,
                settings: vm.settings,
                onStartOrEndRide: { vm.startOrEndRide() },
                onOpenPairing: { vm.isPairingSheetPresented = true }
            )
            .padding(11)
            .background(glassCardBackground(cornerRadius: 24))
        }
    }
    
    // MARK: - Tactical Push-to-Talk Control
    private var tacticalPushToTalkBar: some View {
        let isTransmitting = vm.audioManager.isPushToTalkPressed || vm.audioManager.isOpenMicEnabled
        let barColor: Color = vm.audioManager.isPushToTalkPressed
            ? CockpitTheme.neonCoral
            : (vm.audioManager.isOpenMicEnabled ? CockpitTheme.neonGreen : CockpitTheme.neonCyan.opacity(0.22))
        
        return ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(barColor)
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(
                            isTransmitting ? Color.white.opacity(0.6) : CockpitTheme.neonCyan.opacity(0.55),
                            lineWidth: isTransmitting ? 2 : 1.2
                        )
                )
            
            HStack(spacing: 12) {
                // Live 12-Bar Audio Spectrum Visualizer
                HStack(spacing: 3) {
                    ForEach(0..<vm.audioManager.audioBands.count, id: \.self) { idx in
                        let level = CGFloat(vm.audioManager.audioBands[idx])
                        Capsule()
                            .fill(isTransmitting ? Color.white : CockpitTheme.neonCyan)
                            .frame(width: 3.5, height: isTransmitting ? max(8, level * 34) : 10)
                            .animation(.easeOut(duration: 0.08), value: level)
                    }
                }
                .frame(height: 34)
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(pttHeadlineText)
                        .font(.system(size: 15, weight: .black, design: .rounded))
                        .foregroundColor(vm.audioManager.isOpenMicEnabled && !vm.audioManager.isPushToTalkPressed ? .black : .white)
                    
                    Text(pttSubtitleText)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundColor(
                            vm.audioManager.isOpenMicEnabled && !vm.audioManager.isPushToTalkPressed
                            ? .black.opacity(0.75)
                            : .white.opacity(0.75)
                        )
                }
                
                Spacer()
                
                Image(systemName: isTransmitting ? "waveform.circle.fill" : "hand.tap.fill")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundColor(vm.audioManager.isOpenMicEnabled && !vm.audioManager.isPushToTalkPressed ? .black : .white)
                    .scaleEffect(isTransmitting ? 1.12 : 1.0)
                    .animation(.spring(response: 0.25, dampingFraction: 0.6), value: isTransmitting)
            }
            .padding(.horizontal, 14)
        }
        .frame(height: 56)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if !vm.audioManager.isPushToTalkPressed {
                        vm.audioManager.beginPushToTalk()
                    }
                }
                .onEnded { _ in
                    vm.audioManager.endPushToTalk()
                }
        )
    }
    
    private var pttHeadlineText: String {
        if vm.audioManager.isPushToTalkPressed {
            if let partner = vm.radioManager.connectedPartnerName {
                return "TRANSMITTING TO \(partner.uppercased())"
            } else {
                return "MIC LIVE • SOLO MONITOR"
            }
        } else if vm.audioManager.isOpenMicEnabled {
            return vm.audioManager.isVoiceGateOpen ? "VOICE GATE OPEN • TRANSMITTING" : "OPEN MIC • WIND GATE STANDBY"
        } else {
            return "HOLD TO TALK"
        }
    }
    
    private var pttSubtitleText: String {
        if vm.audioManager.isPushToTalkPressed {
            return vm.radioManager.isPaired ? "Release thumb when finished speaking" : "Testing mic levels • Tap Partners to connect"
        } else if vm.audioManager.isOpenMicEnabled {
            return vm.radioManager.isPaired ? "Auto-transmits when you speak above wind noise" : "Speak to test Wind-Noise Gate • Tap Partners to pair"
        } else {
            return vm.radioManager.isPaired ? "Connected to \(vm.radioManager.connectedPartnerName ?? "Partner")" : "Hold to test mic or talk when paired"
        }
    }
    
    // MARK: - Helper Overlays
    private func toastPill(text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "bolt.horizontal.circle.fill")
                .foregroundColor(CockpitTheme.neonCyan)
            Text(text)
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundColor(.white)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(
            Capsule()
                .fill(Color.black.opacity(0.85))
                .overlay(Capsule().stroke(CockpitTheme.neonCyan.opacity(0.5), lineWidth: 1))
                .shadow(radius: 8)
        )
    }
    
    private var dropPinInstructionBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.point.up.left.fill")
                .foregroundColor(.black)
            Text("Tap anywhere on the map to drop your destination pin")
                .font(.system(size: 13, weight: .heavy, design: .rounded))
                .foregroundColor(.black)
            Spacer()
            Button("Cancel") {
                vm.isDropPinModeActive = false
            }
            .font(.system(size: 12, weight: .black))
            .foregroundColor(.black.opacity(0.75))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(CockpitTheme.neonAmber)
                .shadow(radius: 6)
        )
    }
    
    private func glassCardBackground(cornerRadius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(CockpitTheme.deepGlass)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.ultraThinMaterial)
            )
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(CockpitTheme.cardBorder, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}

// MARK: - Isolated High-Frequency Subviews (Prevents Rebuilding Map on Timer/Speed/Audio Ticks)

private struct IsolatedSpeedometerCard: View {
    @ObservedObject var locationManager: LocationManager
    @ObservedObject var settings: AppSettingsManager
    let onOpenSettings: () -> Void
    
    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(String(format: "%.1f", locationManager.currentSpeedMph))
                        .font(.system(size: 30, weight: .black, design: .rounded))
                        .foregroundColor(.white)
                        .contentTransition(.numericText())
                    
                    Text("MPH")
                        .font(.system(size: 10, weight: .heavy, design: .rounded))
                        .foregroundColor(CockpitTheme.neonCyan)
                }
                
                HStack(spacing: 5) {
                    Label(locationManager.cardinalHeading, systemImage: "safari.fill")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundColor(.white.opacity(0.75))
                    
                    Text(String(format: "%.0f ft", locationManager.currentAltitudeFeet))
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.55))
                    
                    if settings.showLiveGradeAndElevationChart {
                        let grade = locationManager.currentGradePercent
                        Text(String(format: "%+.1f%%", grade))
                            .font(.system(size: 9, weight: .black, design: .rounded))
                            .foregroundColor(grade >= 2.5 ? CockpitTheme.neonAmber : (grade <= -2.5 ? CockpitTheme.neonCyan : CockpitTheme.neonGreen))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.white.opacity(0.1)))
                    }
                }
            }
            
            Spacer(minLength: 2)
            
            Button(action: onOpenSettings) {
                VStack(spacing: 2) {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(CockpitTheme.neonCyan)
                    Text("Setup")
                        .font(.system(size: 8, weight: .bold, design: .rounded))
                        .foregroundColor(.white.opacity(0.7))
                }
                .frame(width: 38, height: 42)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(CockpitTheme.deepGlass)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.ultraThinMaterial))
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(CockpitTheme.cardBorder, lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
        )
    }
}

private struct IsolatedRideComputerStrip: View {
    @ObservedObject var metricsManager: RideMetricsManager
    
    var body: some View {
        HStack(spacing: 0) {
            computerCell(
                label: "DISTANCE",
                value: String(format: "%.2f", metricsManager.totalDistanceMiles),
                unit: "MI"
            )
            
            stripDivider
            
            computerCell(
                label: metricsManager.isAutoPaused ? "AUTO-PAUSE" : (metricsManager.isPaused ? "PAUSED" : "RIDE TIME"),
                value: metricsManager.formattedMovingTime,
                unit: "",
                highlightColor: (metricsManager.isAutoPaused || metricsManager.isPaused) ? CockpitTheme.neonAmber : .white
            )
            
            stripDivider
            
            computerCell(
                label: "AVG / MAX",
                value: String(format: "%.1f / %.0f", metricsManager.averageSpeedMph, metricsManager.maxSpeedMph),
                unit: "MPH"
            )
            
            stripDivider
            
            computerCell(
                label: "LOGBOOK",
                value: "\(metricsManager.rideHistory.count)",
                unit: "RIDES",
                highlightColor: CockpitTheme.neonCyan
            )
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(CockpitTheme.deepGlass)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.ultraThinMaterial))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(CockpitTheme.cardBorder, lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
        )
    }
    
    private var stripDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.12))
            .frame(width: 1, height: 22)
    }
    
    private func computerCell(label: String, value: String, unit: String, highlightColor: Color = .white) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.system(size: 9, weight: .heavy, design: .rounded))
                .foregroundColor(highlightColor == .white ? .white.opacity(0.55) : highlightColor)
            
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 13, weight: .heavy, design: .rounded))
                    .foregroundColor(highlightColor)
                    .contentTransition(.numericText())
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 8, weight: .bold, design: .rounded))
                        .foregroundColor(.white.opacity(0.55))
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct IsolatedWeatherAndSunsetStrip: View {
    @ObservedObject var weatherManager: WeatherAndDaylightManager
    @ObservedObject var settings: AppSettingsManager
    
    var body: some View {
        HStack(spacing: 8) {
            if settings.showSunsetCountdown {
                let mins = weatherManager.minutesUntilSunset ?? 120
                let tint: Color = mins <= 25 ? CockpitTheme.neonCoral : (mins <= 60 ? CockpitTheme.neonAmber : CockpitTheme.neonCyan)
                HStack(spacing: 4) {
                    Image(systemName: "sunset.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(tint)
                    Text(weatherManager.sunsetCountdownText)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.white.opacity(0.08)))
            }
            
            if settings.showWeatherTemperature {
                HStack(spacing: 4) {
                    Image(systemName: weatherManager.weatherSymbolName)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(CockpitTheme.neonAmber)
                    Text(weatherManager.temperatureFahrenheit != nil ? "\(weatherManager.temperatureFahrenheit!)°F" : "--°F")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.white.opacity(0.08)))
            }
            
            if settings.showWindHeadwindIndicator {
                let isTailwind = weatherManager.relativeWindSummary.contains("Tailwind")
                let isHeadwind = weatherManager.relativeWindSummary.contains("Headwind")
                let windColor: Color = isTailwind ? CockpitTheme.neonGreen : (isHeadwind ? CockpitTheme.neonCoral : CockpitTheme.neonCyan)
                HStack(spacing: 4) {
                    Image(systemName: "wind")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(windColor)
                    Text(weatherManager.relativeWindSummary)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.white.opacity(0.08)))
            }
            
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(CockpitTheme.deepGlass)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.ultraThinMaterial))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(CockpitTheme.cardBorder, lineWidth: 1))
        )
    }
}

private struct IsolatedElevationSparklineStrip: View {
    @ObservedObject var metricsManager: RideMetricsManager
    @ObservedObject var locationManager: LocationManager
    
    var body: some View {
        if metricsManager.isRideActive && metricsManager.liveElevationProfileFeet.count >= 2 {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("ELEVATION")
                        .font(.system(size: 8, weight: .heavy, design: .rounded))
                        .foregroundColor(.white.opacity(0.55))
                    Text(String(format: "+%.0f ft", metricsManager.elevationGainFeet))
                        .font(.system(size: 11, weight: .black, design: .rounded))
                        .foregroundColor(CockpitTheme.neonGreen)
                }
                
                ElevationProfileSparklineView(samples: metricsManager.liveElevationProfileFeet)
                    .frame(height: 22)
                
                Text(String(format: "%+.1f%%", locationManager.currentGradePercent))
                    .font(.system(size: 11, weight: .black, design: .rounded))
                    .foregroundColor(locationManager.currentGradePercent >= 2.0 ? CockpitTheme.neonAmber : CockpitTheme.neonCyan)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(CockpitTheme.deepGlass)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.ultraThinMaterial))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(CockpitTheme.cardBorder, lineWidth: 1))
            )
        }
    }
}

struct ElevationProfileSparklineView: View {
    let samples: [Double]
    
    var body: some View {
        GeometryReader { geo in
            let minAlt = samples.min() ?? 0
            let maxAlt = max(minAlt + 15.0, samples.max() ?? (minAlt + 15.0))
            let range = max(1.0, maxAlt - minAlt)
            let count = samples.count
            
            ZStack {
                Path { path in
                    guard count >= 2 else { return }
                    for (idx, alt) in samples.enumerated() {
                        let x = geo.size.width * CGFloat(idx) / CGFloat(max(1, count - 1))
                        let normY = (alt - minAlt) / range
                        let y = geo.size.height * (1.0 - CGFloat(normY))
                        if idx == 0 {
                            path.move(to: CGPoint(x: x, y: y))
                        } else {
                            path.addLine(to: CGPoint(x: x, y: y))
                        }
                    }
                }
                .stroke(
                    LinearGradient(
                        colors: [CockpitTheme.neonCyan, CockpitTheme.neonGreen],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round)
                )
            }
        }
    }
}

private struct IsolatedBottomIntercomDeck: View {
    @ObservedObject var audioManager: AudioIntercomManager
    @ObservedObject var metricsManager: RideMetricsManager
    @ObservedObject var radioManager: MultipeerRadioManager
    @ObservedObject var settings: AppSettingsManager
    let onStartOrEndRide: () -> Void
    let onOpenPairing: () -> Void
    
    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                if !metricsManager.isRideActive {
                    Button(action: onStartOrEndRide) {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill")
                            Text("Start Ride")
                        }
                        .font(.system(size: 13, weight: .heavy, design: .rounded))
                        .foregroundColor(.black)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(CockpitTheme.neonGreen))
                    }
                } else {
                    HStack(spacing: 5) {
                        Button(action: {
                            metricsManager.togglePause()
                        }) {
                            Image(systemName: metricsManager.isPaused ? "play.fill" : "pause.fill")
                                .font(.system(size: 13, weight: .heavy))
                                .foregroundColor(.black)
                                .frame(width: 32, height: 32)
                                .background(Circle().fill(CockpitTheme.neonAmber))
                        }
                        
                        if settings.showLapSplitButton {
                            Button(action: {
                                metricsManager.recordManualLapSplit()
                            }) {
                                HStack(spacing: 2) {
                                    Image(systemName: "flag.fill")
                                    Text("+Lap")
                                }
                                .font(.system(size: 11, weight: .heavy, design: .rounded))
                                .foregroundColor(.black)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(CockpitTheme.neonCyan))
                            }
                        }
                        
                        Button(action: onStartOrEndRide) {
                            HStack(spacing: 3) {
                                Image(systemName: "flag.checkered")
                                Text("Finish")
                            }
                            .font(.system(size: 11, weight: .heavy, design: .rounded))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(CockpitTheme.neonCoral))
                        }
                    }
                }
                
                Spacer(minLength: 2)
                
                // 1-Tap Replay Last Partner Voice Message ("What did you say?")
                if audioManager.hasLastPartnerMessageToReplay {
                    Button(action: {
                        audioManager.replayLastPartnerVoiceMessage()
                    }) {
                        HStack(spacing: 3) {
                            Image(systemName: "gobackward")
                            Text("Replay")
                        }
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundColor(.black)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(CockpitTheme.neonAmber))
                    }
                }
                
                // Headset / Audio Route Pill
                Button(action: onOpenPairing) {
                    HStack(spacing: 4) {
                        Image(systemName: audioManager.isHeadsetConnected ? "airpodspro" : "speaker.wave.2.fill")
                            .foregroundColor(audioManager.isHeadsetConnected ? CockpitTheme.neonGreen : CockpitTheme.neonCyan)
                        Text(audioManager.audioRouteDescription)
                            .lineLimit(1)
                    }
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.white.opacity(0.9))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.white.opacity(0.1)))
                }
                
                // 1-Tap Mic Echo Test Toggle Right on the Main Deck
                Button(action: {
                    audioManager.isLoopbackTestEnabled.toggle()
                    audioManager.runQuickSpeakerAndHeadsetTest()
                }) {
                    HStack(spacing: 3) {
                        Image(systemName: audioManager.isLoopbackTestEnabled ? "ear.badge.checkmark" : "ear")
                        Text("Echo")
                    }
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundColor(audioManager.isLoopbackTestEnabled ? .black : .white.opacity(0.85))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                    .background(
                        Capsule()
                            .fill(audioManager.isLoopbackTestEnabled ? CockpitTheme.neonCyan : Color.white.opacity(0.1))
                    )
                }
                
                // Hands-Free Open Mic Toggle
                Button(action: {
                    audioManager.toggleOpenMic()
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: audioManager.isOpenMicEnabled ? "mic.fill" : "mic.slash.fill")
                        Text(audioManager.isOpenMicEnabled ? "Open Mic" : "VOX")
                    }
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .foregroundColor(audioManager.isOpenMicEnabled ? .black : .white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 8)
                    .background(
                        Capsule()
                            .fill(audioManager.isOpenMicEnabled ? CockpitTheme.neonGreen : Color.white.opacity(0.12))
                    )
                }
            }
            
            tacticalPushToTalkBar
        }
    }
    
    private var tacticalPushToTalkBar: some View {
        let isTransmitting = audioManager.isPushToTalkPressed || audioManager.isOpenMicEnabled
        let isPlayingTestOrIncoming = audioManager.isPlayingBackAudio || audioManager.isReceivingPartnerVoice
        
        let barColor: Color = {
            if audioManager.isPushToTalkPressed {
                return CockpitTheme.neonCoral
            } else if isPlayingTestOrIncoming {
                return CockpitTheme.neonGreen
            } else if audioManager.isOpenMicEnabled {
                return CockpitTheme.neonGreen.opacity(0.85)
            } else {
                return CockpitTheme.neonCyan.opacity(0.22)
            }
        }()
        
        let useDarkText = (isPlayingTestOrIncoming || audioManager.isOpenMicEnabled) && !audioManager.isPushToTalkPressed
        
        return ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(barColor)
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(
                            (isTransmitting || isPlayingTestOrIncoming) ? Color.white.opacity(0.7) : CockpitTheme.neonCyan.opacity(0.55),
                            lineWidth: (isTransmitting || isPlayingTestOrIncoming) ? 2 : 1.2
                        )
                )
            
            HStack(spacing: 12) {
                HStack(spacing: 3) {
                    ForEach(0..<audioManager.audioBands.count, id: \.self) { idx in
                        let level = CGFloat(audioManager.audioBands[idx])
                        Capsule()
                            .fill(useDarkText ? Color.black : (isTransmitting ? Color.white : CockpitTheme.neonCyan))
                            .frame(width: 3.5, height: (isTransmitting || isPlayingTestOrIncoming) ? max(8, level * 34) : 10)
                    }
                }
                .frame(height: 34)
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(pttHeadlineText)
                        .font(.system(size: 14, weight: .black, design: .rounded))
                        .foregroundColor(useDarkText ? .black : .white)
                        .lineLimit(1)
                    
                    Text(pttSubtitleText)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundColor(useDarkText ? .black.opacity(0.75) : .white.opacity(0.78))
                        .lineLimit(1)
                }
                
                Spacer()
                
                Image(systemName: isPlayingTestOrIncoming ? "speaker.wave.3.fill" : (isTransmitting ? "waveform.circle.fill" : "mic.circle.fill"))
                    .font(.system(size: 25, weight: .bold))
                    .foregroundColor(useDarkText ? .black : .white)
            }
            .padding(.horizontal, 14)
        }
        .frame(height: 58)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if settings.pttTriggerStyle == .holdToTalk {
                        if !audioManager.isPushToTalkPressed {
                            audioManager.beginPushToTalk()
                        }
                    }
                }
                .onEnded { _ in
                    if settings.pttTriggerStyle == .tapToLatch {
                        audioManager.toggleHandsFreeLatchedPTT()
                    } else {
                        audioManager.endPushToTalk()
                    }
                }
        )
    }
    
    private var pttHeadlineText: String {
        if audioManager.isPushToTalkPressed {
            if audioManager.isLatchedHandsFreePTT {
                return "🎙️ HANDS-FREE TALKING (AUTO-STOP ON SILENCE)"
            } else if radioManager.isPaired, let partner = radioManager.connectedPartnerName {
                return "🎙️ TRANSMITTING TO \(partner.uppercased())..."
            } else {
                return "🎙️ RECORDING VOICE TEST... (SPEAK NOW)"
            }
        } else if audioManager.isPlayingBackAudio {
            return "🔊 PLAYING BACK VOICE..."
        } else if audioManager.isReceivingPartnerVoice {
            return "🔊 \(radioManager.connectedPartnerName?.uppercased() ?? "PARTNER") IS SPEAKING..."
        } else if audioManager.isOpenMicEnabled {
            return audioManager.isVoiceGateOpen ? "🎙️ VOICE GATE OPEN • TRANSMITTING" : "OPEN MIC • HANDS-FREE STANDBY"
        } else {
            let verb = settings.pttTriggerStyle == .tapToLatch ? "TAP TO TALK" : "HOLD TO TALK"
            return radioManager.isPaired ? "\(verb) TO \(radioManager.connectedPartnerName?.uppercased() ?? "PARTNER")" : "\(verb) (SOLO MIC TEST)"
        }
    }
    
    private var pttSubtitleText: String {
        if audioManager.isPushToTalkPressed {
            if audioManager.isLatchedHandsFreePTT {
                return "Tap bar or headset button to stop (or pause speaking for 2s)"
            }
            return radioManager.isPaired ? "Release thumb when finished speaking" : "Release thumb to hear your voice play back"
        } else if audioManager.isPlayingBackAudio {
            return "Playing through \(audioManager.audioRouteDescription)"
        } else if audioManager.isReceivingPartnerVoice {
            return "Live incoming intercom via \(audioManager.audioRouteDescription)"
        } else if audioManager.isOpenMicEnabled {
            return radioManager.isPaired ? "Auto-transmits when you speak above wind noise" : "Speak to test Wind-Noise Gate"
        } else {
            let headsetHint = settings.headsetButtonPTTEnabled ? " • Or tap Headset Play button" : ""
            return "\(audioManager.audioRouteDescription)\(headsetHint)"
        }
    }
}

// MARK: - Map Markers
struct HomeBaseMapMarker: View {
    var body: some View {
        VStack(spacing: 2) {
            ZStack {
                Circle()
                    .fill(CockpitTheme.neonAmber)
                    .frame(width: 32, height: 32)
                    .shadow(radius: 4)
                Image(systemName: "house.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.black)
            }
            Text("Home")
                .font(.system(size: 10, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.black.opacity(0.75)))
        }
    }
}

struct SavedPlaceMapMarker: View {
    let name: String
    var body: some View {
        VStack(spacing: 2) {
            ZStack {
                Circle()
                    .fill(CockpitTheme.neonCyan)
                    .frame(width: 26, height: 26)
                    .shadow(radius: 3)
                Image(systemName: "star.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.black)
            }
            Text(name)
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(1)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(Capsule().fill(Color.black.opacity(0.75)))
        }
    }
}

struct DestinationMapMarker: View {
    let name: String
    var body: some View {
        VStack(spacing: 2) {
            ZStack {
                Circle()
                    .fill(CockpitTheme.neonCoral)
                    .frame(width: 34, height: 34)
                    .shadow(radius: 4)
                Image(systemName: "flag.checkered")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
            }
            Text(name)
                .font(.system(size: 10, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.black.opacity(0.8)))
        }
    }
}

struct RidePlanStopMapMarker: View {
    let stopNumber: Int
    let name: String
    let isCurrentTarget: Bool
    let isCompleted: Bool
    
    var body: some View {
        VStack(spacing: 2) {
            ZStack {
                Circle()
                    .fill(isCurrentTarget ? CockpitTheme.neonCoral : (isCompleted ? Color.gray : CockpitTheme.neonCyan))
                    .frame(width: isCurrentTarget ? 34 : 28, height: isCurrentTarget ? 34 : 28)
                    .shadow(radius: 4)
                Text("\(stopNumber)")
                    .font(.system(size: 14, weight: .black, design: .rounded))
                    .foregroundColor(isCurrentTarget ? .white : .black)
            }
            Text(name)
                .font(.system(size: 9, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.black.opacity(0.8)))
        }
    }
}

struct PartnerMapMarker: View {
    let name: String
    let speedMph: Double
    let isTalking: Bool
    let isSignalLost: Bool
    
    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                if isTalking {
                    Circle()
                        .stroke(CockpitTheme.neonGreen, lineWidth: 3)
                        .frame(width: 50, height: 50)
                }
                
                Circle()
                    .fill(isSignalLost ? CockpitTheme.neonAmber : (isTalking ? CockpitTheme.neonGreen : CockpitTheme.neonCyan))
                    .frame(width: 34, height: 34)
                    .shadow(radius: 5)
                
                Image(systemName: isSignalLost ? "exclamationmark.triangle.fill" : (isTalking ? "waveform" : "figure.outdoor.cycle"))
                    .foregroundColor(.black)
                    .font(.system(size: 15, weight: .black))
            }
            
            HStack(spacing: 4) {
                Text(name)
                    .font(.system(size: 10, weight: .heavy, design: .rounded))
                if !isSignalLost {
                    Text(String(format: "%.0f mph", speedMph))
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundColor(CockpitTheme.neonCyan)
                }
            }
            .foregroundColor(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.black.opacity(0.82)))
        }
    }
}

// MARK: - ⚙️ SETTINGS, HOME ADDRESS & MAINTENANCE GARAGE SHEET
struct SettingsAndGarageSheet: View {
    @ObservedObject var vm: BikeSyncViewModel
    @ObservedObject var radioManager: MultipeerRadioManager
    @ObservedObject var audioManager: AudioIntercomManager
    @ObservedObject var metricsManager: RideMetricsManager
    @Environment(\.dismiss) private var dismiss
    @State private var isEditingHomeAddress = false
    @State private var isAddingFavoritePlace = false
    @State private var editedBikeName: String = ""
    
    var body: some View {
        NavigationStack {
            List {
                // 1. HOME BASE ADDRESS MAINTENANCE
                Section {
                    if let home = vm.navManager.homeBase {
                        HStack(spacing: 12) {
                            Image(systemName: "house.circle.fill")
                                .font(.system(size: 32))
                                .foregroundColor(CockpitTheme.neonAmber)
                            
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Saved Home Base")
                                    .font(.system(size: 15, weight: .bold))
                                Text(home.subtitle)
                                    .font(.system(size: 13))
                                    .foregroundColor(.secondary)
                            }
                            
                            Spacer()
                            
                            Button("Route") {
                                vm.navigateHome()
                                dismiss()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(CockpitTheme.neonAmber)
                            .foregroundColor(.black)
                        }
                        .padding(.vertical, 4)
                    } else {
                        Text("No Home Base address saved yet.")
                            .font(.system(size: 14))
                            .foregroundColor(.secondary)
                    }
                    
                    Button {
                        isEditingHomeAddress = true
                    } label: {
                        Label(vm.navManager.homeBase == nil ? "Type Street Address for Home Base..." : "Change Home Street Address...", systemImage: "magnifyingglass")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(CockpitTheme.neonCyan)
                    }
                    
                    Button {
                        vm.setHomeBaseAsCurrentLocation()
                    } label: {
                        Label("Set Current GPS Position as Home Base", systemImage: "location.fill")
                            .font(.system(size: 15, weight: .medium))
                    }
                    
                    if vm.navManager.homeBase != nil {
                        Button(role: .destructive) {
                            vm.navManager.clearHomeBase()
                            vm.showToast("Home Base Cleared")
                        } label: {
                            Label("Clear Saved Home Base", systemImage: "trash")
                        }
                    }
                } header: {
                    Text("Home Base Address")
                } footer: {
                    Text("Your Home Base can be any street address, trailhead, or parking spot.")
                }
                
                // 2. SAVED / FAVORITE PLACES
                Section {
                    if vm.navManager.savedPlaces.isEmpty {
                        Text("No saved favorite places yet.")
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(vm.navManager.savedPlaces) { place in
                            HStack {
                                Image(systemName: "star.circle.fill")
                                    .font(.system(size: 22))
                                    .foregroundColor(CockpitTheme.neonAmber)
                                
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(place.name)
                                        .font(.system(size: 15, weight: .semibold))
                                    if !place.subtitle.isEmpty {
                                        Text(place.subtitle)
                                            .font(.system(size: 12))
                                            .foregroundColor(.secondary)
                                    }
                                }
                                
                                Spacer()
                                
                                Button("Route") {
                                    vm.selectDestinationAndSync(place)
                                    dismiss()
                                }
                                .font(.system(size: 12, weight: .bold))
                                .buttonStyle(.bordered)
                            }
                        }
                        .onDelete { offsets in
                            vm.navManager.removeFavoritePlaces(at: offsets)
                        }
                    }
                    
                    Button {
                        isAddingFavoritePlace = true
                    } label: {
                        Label("Add Favorite Place / Trailhead...", systemImage: "plus.circle.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(CockpitTheme.neonCyan)
                    }
                } header: {
                    Text("Saved Places & Trailheads")
                }
                
                // 3. PARTNER MANAGEMENT & DISTANCE ALERTS
                Section {
                    HStack {
                        Text("Your Bike Name")
                        Spacer()
                        TextField("Name", text: $editedBikeName)
                            .multilineTextAlignment(.trailing)
                            .foregroundColor(CockpitTheme.neonCyan)
                            .submitLabel(.done)
                            .onSubmit {
                                vm.radioManager.updateRiderName(editedBikeName)
                            }
                    }
                    
                    Picker("Distance Warning Alert", selection: $vm.settings.partnerDistanceAlertFeet) {
                        Text("Off").tag(0.0)
                        Text("100 ft apart").tag(100.0)
                        Text("250 ft apart").tag(250.0)
                        Text("500 ft apart").tag(500.0)
                        Text("1,000 ft apart").tag(1000.0)
                    }
                    
                    Toggle("Partner Low-Battery Alert (< 20%)", isOn: $vm.settings.partnerBatteryAlertEnabled)
                    
                    if !radioManager.savedPartners.isEmpty {
                        ForEach(radioManager.savedPartners) { partner in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(partner.displayName)
                                        .font(.system(size: 15, weight: .bold))
                                    Text(partner.autoReconnect ? "Auto-Reconnect Enabled" : "Manual Pair Only")
                                        .font(.system(size: 12))
                                        .foregroundColor(partner.autoReconnect ? CockpitTheme.neonGreen : .secondary)
                                }
                                Spacer()
                                Button(partner.autoReconnect ? "Auto" : "Manual") {
                                    radioManager.toggleAutoReconnect(for: partner)
                                }
                                .buttonStyle(.bordered)
                                
                                Button(role: .destructive) {
                                    radioManager.removeSavedPartner(partner)
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundColor(.red)
                                }
                                .buttonStyle(.plain)
                                .padding(.leading, 6)
                            }
                        }
                    }
                    
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            vm.isPairingSheetPresented = true
                        }
                    } label: {
                        Label("Open Partner Scanner & Pairing Hub...", systemImage: "person.2.wave.2.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(CockpitTheme.neonGreen)
                    }
                } header: {
                    Text("Partner Management & Range Alerts")
                } footer: {
                    Text("Saved partners with Auto-Reconnect enabled will automatically link up whenever both phones open BikeSync.")
                }
                
                // 4. INTERCOM AUDIO, MUSIC MIXING & HANDS-FREE PTT
                Section {
                    HStack {
                        Label("Bluetooth Audio Output", systemImage: "airpodspro")
                        Spacer()
                        Text(audioManager.audioRouteDescription)
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                        BluetoothAudioRoutePicker()
                            .frame(width: 34, height: 34)
                    }
                    
                    Picker("Music & Podcast Behavior", selection: $vm.settings.backgroundAudioMixMode) {
                        ForEach(BackgroundAudioMixMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    
                    Picker("PTT Trigger Mode", selection: $vm.settings.pttTriggerStyle) {
                        ForEach(PTTTriggerStyle.allCases) { style in
                            Text(style.rawValue).tag(style)
                        }
                    }
                    
                    Toggle("Headset Play/Pause Button Triggers PTT", isOn: $vm.settings.headsetButtonPTTEnabled)
                    
                    Toggle("Speed-Adaptive Wind Volume Boost", isOn: $vm.settings.speedAdaptiveVolumeEnabled)
                    
                    if vm.settings.speedAdaptiveVolumeEnabled {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Max High-Speed Boost (at 22+ mph)")
                                Spacer()
                                Text(String(format: "+%.0f%%", vm.settings.speedAdaptiveMaxBoost * 100))
                                    .font(.system(size: 13, weight: .bold, design: .rounded))
                                    .foregroundColor(CockpitTheme.neonAmber)
                            }
                            Slider(value: $vm.settings.speedAdaptiveMaxBoost, in: 0.15...0.80, step: 0.05)
                                .tint(CockpitTheme.neonAmber)
                        }
                        .padding(.vertical, 2)
                    }
                    
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Open-Mic Wind Noise Gate")
                            Spacer()
                            Text(String(format: "%.0f%%", vm.settings.openMicWindGateThreshold * 200))
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .foregroundColor(CockpitTheme.neonCyan)
                        }
                        Slider(value: $vm.settings.openMicWindGateThreshold, in: 0.02...0.45, step: 0.02)
                            .tint(CockpitTheme.neonCyan)
                        Text("Increase if heavy bike wind triggers Open Mic while riding.")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 4)
                    
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Partner Voice Volume Boost")
                            Spacer()
                            Text(String(format: "%.0f%%", vm.settings.incomingVoiceVolumeBoost * 100))
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .foregroundColor(CockpitTheme.neonGreen)
                        }
                        Slider(value: $vm.settings.incomingVoiceVolumeBoost, in: 0.5...2.0, step: 0.1)
                            .tint(CockpitTheme.neonGreen)
                    }
                    .padding(.vertical, 4)
                    
                    Toggle("Spoken Voice Alerts", isOn: $vm.settings.voicePromptsEnabled)
                    Toggle("Walkie-Talkie PTT Chirp Tone", isOn: $vm.settings.walkieChirpEnabled)
                    Toggle("Mic Loopback Test (Hear Yourself)", isOn: $audioManager.isLoopbackTestEnabled)
                } header: {
                    Text("Audio, Music Ducking & Hands-Free PTT")
                } footer: {
                    Text("When 'Headset Play/Pause Button Triggers PTT' is enabled, tapping the button on your AirPods, Shokz, or handlebar media remote toggles talking hands-free.")
                }
                
                // 5. WEATHER, SUNSET & ELEVATION HUD TOGGLES
                Section {
                    Toggle("Sunset Countdown Pill (Offline Solar Math)", isOn: $vm.settings.showSunsetCountdown)
                    Toggle("Live Weather Temperature Pill", isOn: $vm.settings.showWeatherTemperature)
                    Toggle("Headwind / Tailwind Indicator Pill", isOn: $vm.settings.showWindHeadwindIndicator)
                    Toggle("Hill Grade % & Live Elevation Sparkline", isOn: $vm.settings.showLiveGradeAndElevationChart)
                    Toggle("Show +Lap Split Button During Rides", isOn: $vm.settings.showLapSplitButton)
                    Toggle("Spoken 1.0-Mile Split Announcements", isOn: $vm.settings.mileSplitVoiceAnnouncementsEnabled)
                } header: {
                    Text("Weather, Sunset, Elevation & Lap Splits")
                }
                
                // 5. DISPLAY, MAP & CYCLING COMPUTER
                Section {
                    Toggle("Keep Screen Awake During Ride", isOn: $vm.settings.keepScreenAwake)
                    Toggle("Auto-Pause When Stopped (< 1.5 mph)", isOn: $vm.settings.autoPauseEnabled)
                    
                    Picker("Map Display Style", selection: $vm.settings.mapStyle) {
                        ForEach(MapDisplayStyle.allCases) { style in
                            Text(style.rawValue).tag(style)
                        }
                    }
                    
                    Toggle("3D Course-Up Compass Rotation", isOn: $vm.settings.followHeadingMode)
                    
                    Stepper(value: $vm.settings.riderWeightLbs, in: 80...350, step: 5) {
                        HStack {
                            Text("Rider Weight (Calorie Math)")
                            Spacer()
                            Text("\(Int(vm.settings.riderWeightLbs)) lbs")
                                .foregroundColor(.secondary)
                        }
                    }
                    
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            vm.isLogbookSheetPresented = true
                        }
                    } label: {
                        Label("View Ride History Logbook (\(metricsManager.rideHistory.count) rides)", systemImage: "clock.arrow.circlepath")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(CockpitTheme.neonCyan)
                    }
                } header: {
                    Text("Map, Screen & Bike Computer")
                }
            }
            .navigationTitle("Settings & Garage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if !editedBikeName.isEmpty && editedBikeName != vm.radioManager.myRiderName {
                            vm.radioManager.updateRiderName(editedBikeName)
                        }
                        dismiss()
                    }
                }
            }
            .onAppear {
                editedBikeName = vm.radioManager.myRiderName
            }
            .sheet(isPresented: $isEditingHomeAddress) {
                AddressPickerSheet(
                    vm: vm,
                    title: "Set Home Base Address",
                    prompt: "Type your home street address..."
                ) { chosenDest in
                    vm.navManager.setHomeBaseFromAddress(chosenDest)
                    vm.showToast("Home Base Updated: \(chosenDest.name)")
                }
            }
            .sheet(isPresented: $isAddingFavoritePlace) {
                AddressPickerSheet(
                    vm: vm,
                    title: "Add Favorite Place",
                    prompt: "Search trailhead, park, cafe, or address..."
                ) { chosenDest in
                    vm.navManager.saveFavoritePlace(chosenDest)
                    vm.showToast("Saved \(chosenDest.name) to Favorites ★")
                }
            }
        }
    }
}

// MARK: - Dedicated Address Picker Sheet (For Setting Home Address or Adding Favorites)
struct AddressPickerSheet: View {
    @ObservedObject var vm: BikeSyncViewModel
    let title: String
    let prompt: String
    let onPicked: (NavDestination) -> Void
    
    @Environment(\.dismiss) private var dismiss
    @State private var query: String = ""
    @FocusState private var isFocused: Bool
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(CockpitTheme.neonAmber)
                        TextField(prompt, text: $query)
                            .focused($isFocused)
                            .submitLabel(.search)
                            .autocorrectionDisabled()
                            .onSubmit {
                                vm.navManager.performDirectSearch(query: query, near: vm.locationManager.effectiveCoordinate)
                            }
                            .onChange(of: query) { _, newVal in
                                vm.navManager.updateSearchQuery(newVal, near: vm.locationManager.effectiveCoordinate)
                            }
                        if !query.isEmpty {
                            Button {
                                query = ""
                                vm.navManager.updateSearchQuery("", near: vm.locationManager.effectiveCoordinate)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color(UIColor.secondarySystemBackground)))
                    
                    Button("Search") {
                        vm.navManager.performDirectSearch(query: query, near: vm.locationManager.effectiveCoordinate)
                    }
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 14).fill(CockpitTheme.neonAmber))
                }
                .padding(16)
                
                List {
                    Section(vm.navManager.isSearching ? "Searching..." : "Select Address") {
                        ForEach(vm.navManager.suggestions) { item in
                            Button {
                                vm.navManager.resolveSuggestionToDestination(item) { dest in
                                    onPicked(dest)
                                    dismiss()
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "mappin.circle.fill")
                                        .font(.system(size: 22))
                                        .foregroundColor(CockpitTheme.neonAmber)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundColor(.primary)
                                        if !item.subtitle.isEmpty {
                                            Text(item.subtitle)
                                                .font(.system(size: 12))
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Text("Save")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundColor(.black)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 5)
                                        .background(Capsule().fill(CockpitTheme.neonAmber))
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onAppear {
                isFocused = true
            }
        }
    }
}

// MARK: - Destination Search Sheet (Direct Enter Search + Autocomplete + Saved Places)
struct DestinationSearchSheet: View {
    @ObservedObject var vm: BikeSyncViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var query: String = ""
    @FocusState private var isInputFocused: Bool
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(CockpitTheme.neonCyan)
                        
                        TextField("Enter address, park, trail, or city...", text: $query)
                            .focused($isInputFocused)
                            .submitLabel(.search)
                            .autocorrectionDisabled()
                            .onSubmit {
                                executeDirectSearch(autoSelectFirst: false)
                            }
                            .onChange(of: query) { _, newValue in
                                vm.navManager.updateSearchQuery(newValue, near: vm.locationManager.effectiveCoordinate)
                            }
                        
                        if !query.isEmpty {
                            Button(action: {
                                query = ""
                                vm.navManager.updateSearchQuery("", near: vm.locationManager.effectiveCoordinate)
                            }) {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color(UIColor.secondarySystemBackground)))
                    
                    Button(action: {
                        executeDirectSearch(autoSelectFirst: false)
                    }) {
                        Text("Search")
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .foregroundColor(.black)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 14).fill(CockpitTheme.neonCyan))
                    }
                }
                .padding(16)
                
                List {
                    // Active Multi-Stop Ride Plan Itinerary
                    if !vm.navManager.ridePlanStops.isEmpty {
                        Section {
                            ForEach(Array(vm.navManager.ridePlanStops.enumerated()), id: \.element.id) { idx, stop in
                                HStack(spacing: 10) {
                                    ZStack {
                                        Circle()
                                            .fill(idx == vm.navManager.activeStopIndex ? CockpitTheme.neonCoral : CockpitTheme.neonCyan)
                                            .frame(width: 24, height: 24)
                                        Text("\(idx + 1)")
                                            .font(.system(size: 12, weight: .black, design: .rounded))
                                            .foregroundColor(idx == vm.navManager.activeStopIndex ? .white : .black)
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(stop.name)
                                            .font(.system(size: 14, weight: .bold))
                                        Text(idx == vm.navManager.activeStopIndex ? "Active Leg" : (idx < vm.navManager.activeStopIndex ? "Completed" : "Upcoming Stop"))
                                            .font(.system(size: 11))
                                            .foregroundColor(idx == vm.navManager.activeStopIndex ? CockpitTheme.neonGreen : .secondary)
                                    }
                                    Spacer()
                                    Button(role: .destructive) {
                                        vm.navManager.removeStopFromRidePlan(at: idx, from: vm.locationManager.effectiveCoordinate)
                                        vm.shareCurrentRidePlanWithPartner()
                                    } label: {
                                        Image(systemName: "minus.circle.fill")
                                            .foregroundColor(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            
                            Button {
                                vm.shareCurrentRidePlanWithPartner()
                                dismiss()
                            } label: {
                                Label("Share Ride Plan with Partner (\(vm.navManager.ridePlanStops.count) stops)", systemImage: "paperplane.fill")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundColor(CockpitTheme.neonGreen)
                            }
                        } header: {
                            Text("Active Ride Plan Itinerary")
                        }
                    }
                    
                    // Quick Actions & Home Base
                    Section("Home Base & Map Pin") {
                        if let home = vm.navManager.homeBase {
                            Button(action: {
                                vm.navigateHome()
                                dismiss()
                            }) {
                                HStack {
                                    Image(systemName: "house.circle.fill")
                                        .font(.system(size: 24))
                                        .foregroundColor(CockpitTheme.neonAmber)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Route to Home Base")
                                            .font(.system(size: 15, weight: .bold))
                                            .foregroundColor(.primary)
                                        Text(home.subtitle)
                                            .font(.system(size: 12))
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Text("Go")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundColor(.black)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 5)
                                        .background(Capsule().fill(CockpitTheme.neonAmber))
                                }
                            }
                        } else {
                            Button(action: {
                                dismiss()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                    vm.isSettingsSheetPresented = true
                                }
                            }) {
                                Label("Set Up Your Home Base Address...", systemImage: "house.badge.plus")
                                    .foregroundColor(CockpitTheme.neonAmber)
                            }
                        }
                        
                        Button(action: {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                vm.isDropPinModeActive = true
                            }
                        }) {
                            Label("Drop a Pin Directly on Map", systemImage: "mappin.and.ellipse")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(CockpitTheme.neonCyan)
                        }
                    }
                    
                    // Saved Favorite Places
                    if !vm.navManager.savedPlaces.isEmpty && query.isEmpty {
                        Section("Saved Places & Trailheads") {
                            ForEach(vm.navManager.savedPlaces) { place in
                                Button {
                                    vm.selectDestinationAndSync(place)
                                    dismiss()
                                } label: {
                                    HStack {
                                        Image(systemName: "star.circle.fill")
                                            .font(.system(size: 22))
                                            .foregroundColor(CockpitTheme.neonAmber)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(place.name)
                                                .font(.system(size: 15, weight: .semibold))
                                                .foregroundColor(.primary)
                                            if !place.subtitle.isEmpty {
                                                Text(place.subtitle)
                                                    .font(.system(size: 12))
                                                    .foregroundColor(.secondary)
                                            }
                                        }
                                        Spacer()
                                        Text("Route")
                                            .font(.system(size: 12, weight: .bold))
                                            .foregroundColor(.black)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(Capsule().fill(CockpitTheme.neonCyan))
                                    }
                                }
                            }
                        }
                    }
                    
                    // Direct Search Action when typing
                    if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                        Section {
                            Button(action: {
                                executeDirectSearch(autoSelectFirst: true)
                            }) {
                                HStack {
                                    Image(systemName: "arrow.triangle.turn.up.right.circle.fill")
                                        .font(.system(size: 20))
                                        .foregroundColor(CockpitTheme.neonGreen)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Route directly to \"\(query)\"")
                                            .font(.system(size: 15, weight: .bold))
                                            .foregroundColor(.primary)
                                        Text("Finds best match and starts turn-by-turn route immediately")
                                            .font(.system(size: 11))
                                            .foregroundColor(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    
                    // Live Autocomplete & Search Results
                    Section(vm.navManager.isSearching ? "Searching Maps..." : "Matching Locations") {
                        if let err = vm.navManager.searchErrorMessage {
                            Text(err)
                                .font(.system(size: 13))
                                .foregroundColor(.secondary)
                        }
                        
                        ForEach(vm.navManager.suggestions) { item in
                            HStack(spacing: 8) {
                                Button(action: {
                                    vm.navManager.selectSuggestion(item, from: vm.locationManager.effectiveCoordinate, addToPlan: false) { dest in
                                        vm.frameDestination(dest)
                                        vm.shareCurrentRidePlanWithPartner()
                                        vm.showToast("Routing to \(dest.name)")
                                    }
                                    dismiss()
                                }) {
                                    HStack(spacing: 10) {
                                        Image(systemName: "mappin.circle.fill")
                                            .font(.system(size: 22))
                                            .foregroundColor(CockpitTheme.neonCoral)
                                        
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.title)
                                                .font(.system(size: 15, weight: .semibold))
                                                .foregroundColor(.primary)
                                            if !item.subtitle.isEmpty {
                                                Text(item.subtitle)
                                                    .font(.system(size: 12))
                                                    .foregroundColor(.secondary)
                                            }
                                        }
                                        
                                        Spacer()
                                        
                                        Text("Route")
                                            .font(.system(size: 12, weight: .bold, design: .rounded))
                                            .foregroundColor(.black)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(Capsule().fill(CockpitTheme.neonCyan))
                                    }
                                }
                                .buttonStyle(.plain)
                                
                                // Add as Multi-Stop Waypoint Button
                                Button {
                                    vm.navManager.selectSuggestion(item, from: vm.locationManager.effectiveCoordinate, addToPlan: true) { dest in
                                        vm.frameDestination(dest)
                                        vm.shareCurrentRidePlanWithPartner()
                                        vm.showToast("Added Stop #\(vm.navManager.ridePlanStops.count): \(dest.name)")
                                    }
                                } label: {
                                    Text("+Stop")
                                        .font(.system(size: 11, weight: .bold, design: .rounded))
                                        .foregroundColor(CockpitTheme.neonAmber)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                        .background(Capsule().stroke(CockpitTheme.neonAmber, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                                
                                // Quick Save to Favorites button
                                Button {
                                    vm.navManager.resolveSuggestionToDestination(item) { dest in
                                        vm.navManager.saveFavoritePlace(dest)
                                        vm.showToast("Saved \(dest.name) to Favorites ★")
                                    }
                                } label: {
                                    Image(systemName: "star")
                                        .font(.system(size: 15, weight: .bold))
                                        .foregroundColor(CockpitTheme.neonAmber)
                                        .padding(4)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Navigation & Places")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .onAppear {
                isInputFocused = true
            }
        }
    }
    
    private func executeDirectSearch(autoSelectFirst: Bool) {
        vm.navManager.performDirectSearch(
            query: query,
            near: vm.locationManager.effectiveCoordinate,
            autoSelectFirst: autoSelectFirst
        ) { dest in
            vm.selectDestinationAndSync(dest)
            dismiss()
        }
    }
}

// MARK: - 👥 PARTNER PAIRING, SAVED PARTNERS & INTERCOM HUB SHEET
struct PairingAndAudioSheet: View {
    @ObservedObject var vm: BikeSyncViewModel
    @ObservedObject var radioManager: MultipeerRadioManager
    @ObservedObject var audioManager: AudioIntercomManager
    @Environment(\.dismiss) private var dismiss
    @State private var editedName: String = ""
    
    var body: some View {
        NavigationStack {
            List {
                // 1. Current Connection Status
                Section("Current Pairing Status") {
                    HStack(spacing: 12) {
                        if radioManager.connectionState == .connecting {
                            ProgressView()
                                .tint(CockpitTheme.neonCyan)
                        } else {
                            Circle()
                                .fill(radioManager.isPaired ? CockpitTheme.neonGreen : Color.orange)
                                .frame(width: 12, height: 12)
                        }
                        
                        VStack(alignment: .leading, spacing: 2) {
                            Text(
                                radioManager.isPaired
                                ? "Paired with \(radioManager.connectedPartnerName ?? "Partner")"
                                : (radioManager.connectionState == .connecting
                                   ? "Linking with \(radioManager.connectedPartnerName ?? "Partner")..."
                                   : "Riding Solo (Not Paired)")
                            )
                            .font(.system(size: 16, weight: .bold))
                            
                            Text(radioManager.pairingStatusMessage)
                                .font(.system(size: 12))
                                .foregroundColor(radioManager.isPaired ? CockpitTheme.neonGreen : .secondary)
                        }
                        
                        Spacer()
                        
                        if radioManager.isPaired {
                            Button("Unpair") {
                                radioManager.disconnectPartner()
                            }
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(CockpitTheme.neonCoral)
                        }
                    }
                    
                    if radioManager.isPaired {
                        Button {
                            vm.calibrateSideBySideZeroDistance()
                            dismiss()
                        } label: {
                            Label("Calibrate Side-by-Side Distance (Zero Out GPS Drift)", systemImage: "scope")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(CockpitTheme.neonCyan)
                        }
                        
                        Button {
                            vm.frameBothRidersOnMap()
                            dismiss()
                        } label: {
                            Label("Zoom Map to Frame Both Bikes", systemImage: "arrow.up.left.and.down.right.magnifyingglass")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(CockpitTheme.neonGreen)
                        }
                    }
                }
                
                // 2. Quick Tactical Pings (When Paired)
                if radioManager.isPaired {
                    Section("Send Quick Alert Ping to Partner") {
                        ForEach(QuickAlertPing.allCases) { ping in
                            Button {
                                vm.sendQuickPingToPartner(ping)
                                dismiss()
                            } label: {
                                Label(ping.rawValue, systemImage: ping.icon)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(CockpitTheme.neonAmber)
                            }
                        }
                    }
                }
                
                // 3. Incoming Invitation Alert
                if let invite = radioManager.pendingInvitation {
                    Section("Incoming Pairing Request") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("\(invite.peerID.displayName) wants to pair with you")
                                .font(.system(size: 15, weight: .bold))
                            HStack(spacing: 12) {
                                Button("Accept & Pair") {
                                    radioManager.respondToInvitation(accept: true)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.green)
                                
                                Button("Decline") {
                                    radioManager.respondToInvitation(accept: false)
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                
                // 4. Select Nearby Cyclist to Pair With
                Section {
                    if radioManager.discoveredRiders.isEmpty {
                        HStack(spacing: 12) {
                            ProgressView()
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Scanning for nearby cyclists...")
                                    .font(.system(size: 14, weight: .medium))
                                Text("Make sure BikeSync is open on both phones & both have the latest version installed")
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    } else {
                        ForEach(radioManager.discoveredRiders) { rider in
                            HStack {
                                Image(systemName: "bicycle.circle.fill")
                                    .font(.system(size: 26))
                                    .foregroundColor(CockpitTheme.neonCyan)
                                
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rider.riderName)
                                        .font(.system(size: 16, weight: .bold))
                                    Text(
                                        radioManager.connectedPeer == rider.peerID && radioManager.isPaired
                                        ? "Connected ✅"
                                        : (radioManager.connectionState == .connecting
                                           ? "Handshaking..."
                                           : "In Radio Range • Tap Pair on ONE Phone")
                                    )
                                    .font(.system(size: 12))
                                    .foregroundColor(CockpitTheme.neonGreen)
                                }
                                
                                Spacer()
                                
                                Button(action: {
                                    radioManager.connectToRider(rider)
                                }) {
                                    Text(
                                        radioManager.connectedPeer == rider.peerID && radioManager.isPaired
                                        ? "Paired ✓"
                                        : (radioManager.connectionState == .connecting ? "Linking..." : "Pair")
                                    )
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundColor(.black)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 7)
                                    .background(
                                        Capsule().fill(
                                            radioManager.connectedPeer == rider.peerID && radioManager.isPaired
                                            ? CockpitTheme.neonCyan
                                            : CockpitTheme.neonGreen
                                        )
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    
                    Button(action: {
                        radioManager.rescanForRiders()
                    }) {
                        Label("Reset Radio & Refresh Radar Scan", systemImage: "arrow.triangle.2.circlepath")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(CockpitTheme.neonCyan)
                    }
                } header: {
                    Text("Nearby Cyclists (Tap Pair on ONE Phone)")
                } footer: {
                    Text("Tip: Only tap Pair on ONE phone — the other phone automatically accepts within 1–2 seconds.")
                }
                
                // 5. Saved Trusted Partners
                if !radioManager.savedPartners.isEmpty {
                    Section {
                        ForEach(radioManager.savedPartners) { partner in
                            HStack {
                                Image(systemName: "person.badge.shield.checkmark.fill")
                                    .foregroundColor(CockpitTheme.neonGreen)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(partner.displayName)
                                        .font(.system(size: 15, weight: .bold))
                                    Text("Last paired \(partner.lastConnectedDate.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Toggle("Auto", isOn: Binding(
                                    get: { partner.autoReconnect },
                                    set: { _ in radioManager.toggleAutoReconnect(for: partner) }
                                ))
                                .labelsHidden()
                            }
                        }
                    } header: {
                        Text("Saved Trusted Partners (Auto-Reconnect)")
                    }
                }
                
                // 6. Solo Testing / Virtual Partner Demo & Bluetooth Audio
                Section("Solo Verification & Headset Check") {
                    HStack {
                        Label("Bluetooth Headset Output", systemImage: "airpodspro")
                        Spacer()
                        Text(audioManager.audioRouteDescription)
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                        BluetoothAudioRoutePicker()
                            .frame(width: 34, height: 34)
                    }
                    
                    if !radioManager.isVirtualPartnerActive {
                        Button(action: {
                            radioManager.startVirtualPartner(around: vm.locationManager.effectiveCoordinate)
                            dismiss()
                        }) {
                            HStack {
                                Image(systemName: "person.wave.2.fill")
                                    .foregroundColor(CockpitTheme.neonCyan)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Pair with Virtual Partner (Solo Test Mode)")
                                        .font(.system(size: 14, weight: .bold))
                                        .foregroundColor(.primary)
                                    Text("Simulates a 2nd cyclist on the map and echoes your walkie-talkie voice back so you can test everything on one phone")
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                    } else {
                        Button("Disconnect Virtual Partner") {
                            radioManager.stopVirtualPartner()
                        }
                        .foregroundColor(CockpitTheme.neonCoral)
                    }
                    
                    Toggle("Mic Loopback Test (Hear Yourself in Headset)", isOn: $audioManager.isLoopbackTestEnabled)
                        .font(.system(size: 14, weight: .medium))
                }
                
                // 7. Your Rider Identity
                Section("Your Bike Display Name") {
                    HStack {
                        TextField("Your Name (e.g. Jordan)", text: $editedName)
                            .submitLabel(.done)
                            .onSubmit {
                                radioManager.updateRiderName(editedName)
                            }
                        
                        if editedName != radioManager.myRiderName && !editedName.isEmpty {
                            Button("Save") {
                                radioManager.updateRiderName(editedName)
                            }
                            .font(.system(size: 13, weight: .bold))
                        }
                    }
                    
                    Toggle("Auto-Accept Partner Requests", isOn: $radioManager.autoAcceptInvitations)
                        .font(.system(size: 14))
                }
            }
            .navigationTitle("Partners & Intercom")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if !editedName.isEmpty && editedName != radioManager.myRiderName {
                            radioManager.updateRiderName(editedName)
                        }
                        dismiss()
                    }
                }
            }
            .onAppear {
                editedName = radioManager.myRiderName
            }
        }
    }
}

// MARK: - 🕒 RIDE HISTORY LOGBOOK SHEET
struct RideLogbookSheet: View {
    @ObservedObject var vm: BikeSyncViewModel
    @ObservedObject var metricsManager: RideMetricsManager
    @Environment(\.dismiss) private var dismiss
    
    var body: some View {
        NavigationStack {
            List {
                // Lifetime Stats Header
                Section("Lifetime Totals") {
                    HStack(spacing: 12) {
                        lifetimeStat(label: "RIDES", value: "\(metricsManager.rideHistory.count)")
                        lifetimeStat(label: "MILES", value: String(format: "%.1f", metricsManager.lifetimeMiles))
                        lifetimeStat(label: "CLIMB", value: String(format: "%.0f ft", metricsManager.lifetimeElevationFeet))
                        lifetimeStat(label: "ENERGY", value: String(format: "%.0f kcal", metricsManager.lifetimeCalories))
                    }
                    .padding(.vertical, 6)
                }
                
                // Past Rides Log (Tap any ride for Route Replay Map & Lap Splits)
                Section("Past Rides (Tap for Route Replay Map)") {
                    if metricsManager.rideHistory.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "bicycle")
                                .font(.system(size: 30))
                                .foregroundColor(.secondary)
                            Text("No completed rides saved yet.")
                                .font(.system(size: 14, weight: .semibold))
                            Text("Tap 'Start Ride' on the dashboard and 'Finish' when done to log your rides and GPS route replay here.")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                    } else {
                        ForEach(metricsManager.rideHistory) { ride in
                            NavigationLink {
                                RideRouteReplayDetailView(ride: ride)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(ride.date.formatted(date: .abbreviated, time: .shortened))
                                            .font(.system(size: 14, weight: .bold))
                                        Spacer()
                                        Text(String(format: "%.2f mi", ride.distanceMiles))
                                            .font(.system(size: 16, weight: .black, design: .rounded))
                                            .foregroundColor(CockpitTheme.neonGreen)
                                    }
                                    
                                    HStack(spacing: 12) {
                                        Label(ride.movingTimeFormatted, systemImage: "timer")
                                        Label(String(format: "%.1f mph avg", ride.averageSpeedMph), systemImage: "speedometer")
                                        Label(String(format: "+%.0f ft", ride.elevationGainFeet), systemImage: "arrow.up.right")
                                        Label(String(format: "%.0f kcal", ride.caloriesBurned), systemImage: "flame.fill")
                                    }
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(.secondary)
                                }
                                .padding(.vertical, 4)
                            }
                        }
                        .onDelete { offsets in
                            metricsManager.deleteRides(at: offsets)
                        }
                    }
                }
            }
            .navigationTitle("Ride History Logbook")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
    
    private func lifetimeStat(label: String, value: String) -> some View {
        VStack(spacing: 3) {
            Text(label)
                .font(.system(size: 9, weight: .heavy, design: .rounded))
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 15, weight: .black, design: .rounded))
                .foregroundColor(CockpitTheme.neonCyan)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - 🗺️ INTERACTIVE ROUTE REPLAY MAP, ELEVATION PROFILE & LAP SPLITS DETAIL VIEW
struct RideRouteReplayDetailView: View {
    let ride: CompletedRideSummary
    @State private var mapCamera: MapCameraPosition = .automatic
    
    private var trackCoordinates: [CLLocationCoordinate2D] {
        ride.routeTrack.map { $0.coordinate }
    }
    
    private var altitudeSamples: [Double] {
        ride.routeTrack.map { $0.altitudeFeet }
    }
    
    var body: some View {
        List {
            // 1. Interactive Route Replay Map
            Section("Recorded GPS Route Replay") {
                if trackCoordinates.count >= 2 {
                    Map(position: $mapCamera) {
                        MapPolyline(coordinates: trackCoordinates)
                            .stroke(CockpitTheme.neonCyan, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                        
                        if let start = trackCoordinates.first {
                            Annotation("Start", coordinate: start) {
                                Circle()
                                    .fill(CockpitTheme.neonGreen)
                                    .frame(width: 16, height: 16)
                                    .overlay(Circle().stroke(Color.white, lineWidth: 2))
                            }
                        }
                        if let finish = trackCoordinates.last {
                            Annotation("Finish", coordinate: finish) {
                                Image(systemName: "flag.checkered.circle.fill")
                                    .font(.system(size: 24))
                                    .foregroundColor(CockpitTheme.neonCoral)
                            }
                        }
                    }
                    .frame(height: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else {
                    Text("Short or stationary test ride — ride at least 50 feet outdoors to record a full GPS polyline.")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                        .padding(.vertical, 8)
                }
            }
            
            // 2. Ride Summary Metrics
            Section("Ride Summary") {
                HStack {
                    Text("Distance")
                    Spacer()
                    Text(String(format: "%.2f mi", ride.distanceMiles))
                        .fontWeight(.bold)
                }
                HStack {
                    Text("Moving Time")
                    Spacer()
                    Text(ride.movingTimeFormatted)
                        .fontWeight(.bold)
                }
                HStack {
                    Text("Average / Max Speed")
                    Spacer()
                    Text(String(format: "%.1f / %.1f mph", ride.averageSpeedMph, ride.maxSpeedMph))
                        .fontWeight(.bold)
                }
                HStack {
                    Text("Elevation Gain")
                    Spacer()
                    Text(String(format: "+%.0f ft", ride.elevationGainFeet))
                        .fontWeight(.bold)
                }
                HStack {
                    Text("Active Calories")
                    Spacer()
                    Text(String(format: "%.0f kcal", ride.caloriesBurned))
                        .fontWeight(.bold)
                }
            }
            
            // 3. Elevation Profile Graph
            if altitudeSamples.count >= 2 {
                Section("Elevation Profile") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(String(format: "Low: %.0f ft", altitudeSamples.min() ?? 0))
                            Spacer()
                            Text(String(format: "High: %.0f ft", altitudeSamples.max() ?? 0))
                        }
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.secondary)
                        
                        ElevationProfileSparklineView(samples: altitudeSamples)
                            .frame(height: 64)
                            .padding(.vertical, 4)
                    }
                }
            }
            
            // 4. Mile Splits & Manual Laps
            if !ride.lapSplits.isEmpty {
                Section("Mile Splits & Laps") {
                    ForEach(ride.lapSplits) { split in
                        HStack {
                            Text(split.isAutoMileSplit ? "Mile \(split.lapNumber)" : "Lap \(split.lapNumber)")
                                .font(.system(size: 14, weight: .bold))
                            Spacer()
                            Text(split.formattedDuration)
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                                .foregroundColor(CockpitTheme.neonCyan)
                            Text("•")
                                .foregroundColor(.secondary)
                            Text(String(format: "%.1f mph", split.averageSpeedMph))
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .foregroundColor(CockpitTheme.neonGreen)
                        }
                    }
                }
            }
        }
        .navigationTitle(ride.date.formatted(date: .abbreviated, time: .shortened))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Turn-by-Turn Route Steps Sheet
struct RouteStepsListSheet: View {
    @ObservedObject var vm: BikeSyncViewModel
    @Environment(\.dismiss) private var dismiss
    
    var body: some View {
        NavigationStack {
            List {
                if let dest = vm.navManager.currentDestination {
                    Section("Destination") {
                        HStack {
                            Image(systemName: "flag.checkered.circle.fill")
                                .font(.system(size: 28))
                                .foregroundColor(CockpitTheme.neonCoral)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(dest.name)
                                    .font(.system(size: 16, weight: .bold))
                                if !dest.subtitle.isEmpty {
                                    Text(dest.subtitle)
                                        .font(.system(size: 12))
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                }
                
                Section("Upcoming Turns") {
                    if vm.navManager.routeSteps.isEmpty {
                        Text(vm.navManager.nextStepInstruction ?? "Following direct vector compass route.")
                            .font(.system(size: 14))
                    } else {
                        ForEach(vm.navManager.routeSteps) { step in
                            HStack(spacing: 12) {
                                Text(step.formattedDistance)
                                    .font(.system(size: 13, weight: .black, design: .rounded))
                                    .foregroundColor(CockpitTheme.neonCyan)
                                    .frame(width: 62, alignment: .leading)
                                
                                Text(step.instructions)
                                    .font(.system(size: 14, weight: .medium))
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
            }
            .navigationTitle("Turn-by-Turn Directions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Completed Ride Summary Sheet
struct RideSummarySheet: View {
    let summary: CompletedRideSummary
    let onOpenLogbook: () -> Void
    let onDismiss: () -> Void
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                VStack(spacing: 6) {
                    Image(systemName: "flag.checkered.circle.fill")
                        .font(.system(size: 46))
                        .foregroundColor(CockpitTheme.neonGreen)
                    Text("Ride Saved to Logbook")
                        .font(.system(size: 22, weight: .black, design: .rounded))
                    Text(summary.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                }
                .padding(.top, 10)
                
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    summaryCard(title: "DISTANCE", value: String(format: "%.2f mi", summary.distanceMiles))
                    summaryCard(title: "MOVING TIME", value: summary.movingTimeFormatted)
                    summaryCard(title: "AVG SPEED", value: String(format: "%.1f mph", summary.averageSpeedMph))
                    summaryCard(title: "MAX SPEED", value: String(format: "%.1f mph", summary.maxSpeedMph))
                    summaryCard(title: "ELEVATION GAIN", value: String(format: "%.0f ft", summary.elevationGainFeet))
                    summaryCard(title: "ACTIVE ENERGY", value: String(format: "%.0f kcal", summary.caloriesBurned))
                }
                .padding(.horizontal, 16)
                
                Spacer()
                
                HStack(spacing: 12) {
                    Button(action: onOpenLogbook) {
                        Text("View All Rides")
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(RoundedRectangle(cornerRadius: 16).fill(Color.white.opacity(0.15)))
                    }
                    
                    Button(action: onDismiss) {
                        Text("Done")
                            .font(.system(size: 16, weight: .black, design: .rounded))
                            .foregroundColor(.black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(RoundedRectangle(cornerRadius: 16).fill(CockpitTheme.neonGreen))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
    }
    
    private func summaryCard(title: String, value: String) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.system(size: 10, weight: .heavy, design: .rounded))
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 19, weight: .black, design: .rounded))
                .foregroundColor(.primary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(UIColor.secondarySystemBackground)))
    }
}
