import SwiftUI
import MapKit

// MARK: - Brand Palette for iPhone 17 Pro Super Retina XDR
private enum CockpitTheme {
    static let neonCyan = Color(red: 0.0, green: 0.88, blue: 1.0)
    static let neonGreen = Color(red: 0.05, green: 0.92, blue: 0.52)
    static let neonCoral = Color(red: 1.0, green: 0.25, blue: 0.42)
    static let neonAmber = Color(red: 1.0, green: 0.75, blue: 0.10)
    static let deepGlass = Color(red: 0.05, green: 0.07, blue: 0.11).opacity(0.90)
    static let cardBorder = LinearGradient(
        colors: [Color.white.opacity(0.24), Color.white.opacity(0.05)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

public struct MainDashboardView: View {
    @StateObject private var vm = BikeSyncViewModel()
    @State private var isConfirmingFinishRide: Bool = false
    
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
                        Annotation("Home", coordinate: home.coordinate) {
                            HomeBaseMapMarker()
                        }
                    }
                    
                    // Work Base Annotation
                    if let work = vm.navManager.workBase {
                        Annotation("Work", coordinate: work.coordinate) {
                            WorkBaseMapMarker()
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
                .onMapCameraChange(frequency: .onEnd) { context in
                    vm.handleMapCameraEnded(distance: context.camera.distance)
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 14)
                        .onChanged { _ in
                            vm.userDidManuallyPanMap()
                        }
                )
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
            
            // 2. BOUNDED SCREEN-WIDTH OVERLAY LAYER (Prevents wide HUD rows or long toasts from expanding ZStack beyond screen bounds)
            GeometryReader { geo in
                ZStack {
                    if !vm.isInFocusedRideMode && !vm.isRoutePreviewActive && vm.selectedTab != .map {
                        Color(UIColor.systemGroupedBackground)
                            .ignoresSafeArea()
                    }
                    
                    // MODE-SPECIFIC MAP OVERLAYS (Route Preview, Focused Active Ride, or Pre-Ride Explore)
                    if vm.isRoutePreviewActive {
                        routePreviewOverlay
                    } else if vm.isInFocusedRideMode {
                        focusedRideOverlay
                    } else if vm.selectedTab == .map {
                        exploreMapOverlay
                    } else {
                        embeddedTabContainer
                    }
                    
                    // FLOATING 4-TAB BAR (Visible whenever NOT in Focused Ride Mode or Route Preview)
                    if !vm.isInFocusedRideMode && !vm.isRoutePreviewActive {
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            bottomTabBar
                                .padding(.horizontal, 12)
                                .padding(.bottom, 4)
                        }
                    }
                    
                    // GLOBAL TOAST BANNER
                    if let toast = vm.toastBannerMessage {
                        VStack {
                            toastPill(text: toast)
                                .padding(.horizontal, 16)
                                .padding(.top, 56)
                                .transition(.move(edge: .top).combined(with: .opacity))
                            Spacer()
                        }
                        .allowsHitTesting(false)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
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
                        vm.isFullHubExpandedDuringRide = false
                        vm.selectedTab = .logbook
                    }
                },
                onDismiss: {
                    vm.metricsManager.lastRideSummary = nil
                }
            )
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
        .alert(
            "Incoming Pairing Request",
            isPresented: Binding(
                get: {
                    vm.radioManager.pendingInvitation != nil
                        && !vm.isPairingSheetPresented
                        && !vm.isSettingsSheetPresented
                        && !vm.isSearchSheetPresented
                        && !(vm.selectedTab == .settings && !vm.isInFocusedRideMode && !vm.isRoutePreviewActive)
                },
                set: { _ in }
            ),
            presenting: vm.radioManager.pendingInvitation
        ) { _ in
            Button("Accept & Pair") {
                vm.radioManager.respondToInvitation(accept: true)
            }
            Button("Decline", role: .cancel) {
                vm.radioManager.respondToInvitation(accept: false)
            }
        } message: { invite in
            Text("\(invite.riderName) wants to connect with you for live voice intercom and partner radar.")
        }
        .confirmationDialog("Finish Ride?", isPresented: $isConfirmingFinishRide, titleVisibility: .visible) {
            Button("Finish & Save Ride", role: .destructive) {
                vm.startOrEndRide()
            }
            Button("Keep Riding", role: .cancel) {}
        } message: {
            Text("This will stop recording and save your ride summary to the Logbook.")
        }
        .onAppear {
            AutomatedSelfTestHarness.shared.runIfRequested(on: vm)
        }
    }
    
    // MARK: - Case A: Route Preview Overlay ("Let's Ride" Confirmation Flow)
    private var routePreviewOverlay: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button(action: {
                    vm.cancelRoutePreview()
                }) {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15, weight: .bold))
                        Text("Cancel")
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(glassCardBackground(cornerRadius: 16))
                }
                .buttonStyle(.plain)
                
                HStack(spacing: 6) {
                    Image(systemName: "point.topleft.down.to.point.bottomright.curvepath.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(CockpitTheme.neonCyan)
                    Text(vm.navManager.ridePlanStops.count > 1 ? "\(vm.navManager.ridePlanStops.count)-Stop Route Preview" : "Route Preview")
                        .font(.system(size: 15, weight: .heavy, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(glassCardBackground(cornerRadius: 16))
                
                Spacer()
                
                if vm.radioManager.isPaired {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(CockpitTheme.neonGreen)
                            .frame(width: 7, height: 7)
                        Text("Synced")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundColor(CockpitTheme.neonGreen)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 11)
                    .background(glassCardBackground(cornerRadius: 16))
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
            
            Spacer(minLength: 8)
            
            dockAligned {
                routePreviewRightDock
            }
            
            Spacer(minLength: 8)
            
            routePreviewCard
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
        }
    }
    
    private var routePreviewCard: some View {
        let destName = vm.navManager.currentDestination?.name ?? "Selected Destination"
        let destSubtitle = vm.navManager.currentDestination?.subtitle ?? ""
        
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(CockpitTheme.neonCyan.opacity(0.2))
                        .frame(width: 46, height: 46)
                    Image(systemName: "bicycle")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(CockpitTheme.neonCyan)
                }
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(vm.navManager.ridePlanStops.count > 1 ? "\(vm.navManager.ridePlanStops.count) Stops • \(destName)" : destName)
                        .font(.system(size: 20, weight: .black, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    if !destSubtitle.isEmpty {
                        Text(destSubtitle)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.white.opacity(0.72))
                            .lineLimit(1)
                    }
                }
                
                Spacer(minLength: 4)
            }
            
            if vm.navManager.ridePlanStops.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(vm.navManager.ridePlanStops.enumerated()), id: \.element.id) { idx, stop in
                            Text("\(idx + 1). \(stop.name)")
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .foregroundColor(.black)
                                .lineLimit(1)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(idx == 0 ? CockpitTheme.neonCyan : CockpitTheme.neonAmber))
                        }
                    }
                }
            }
            
            // 3 Metric Chips: Distance, Est. Time, Turns
            HStack(spacing: 8) {
                routePreviewMetricChip(
                    icon: "road.lanes",
                    label: "DISTANCE",
                    value: vm.navManager.isCalculatingRoute
                        ? "..."
                        : String(format: "%.1f mi", vm.navManager.remainingDistanceMiles ?? 0.0),
                    tint: CockpitTheme.neonCyan
                )
                routePreviewMetricChip(
                    icon: "clock.fill",
                    label: "EST. TIME",
                    value: vm.navManager.isCalculatingRoute
                        ? "..."
                        : String(format: "%.0f min", vm.navManager.estimatedTimeMinutes ?? 1.0),
                    tint: CockpitTheme.neonAmber
                )
                routePreviewMetricChip(
                    icon: "arrow.triangle.turn.up.right.diamond.fill",
                    label: "TURNS",
                    value: vm.navManager.isCalculatingRoute
                        ? "..."
                        : "\(max(1, vm.navManager.routeSteps.count))",
                    tint: CockpitTheme.neonGreen
                )
            }
            
            // Secondary Pill Row: + Stop, Turn List, Offline
            HStack(spacing: 8) {
                Button(action: {
                    vm.openAddStopSearch()
                }) {
                    HStack(spacing: 5) {
                        Image(systemName: "plus.circle.fill")
                        Text("+ Stop")
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundColor(CockpitTheme.neonAmber)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.white.opacity(0.1)))
                }
                .buttonStyle(.plain)
                
                Button(action: {
                    vm.isRouteStepsSheetPresented = true
                }) {
                    HStack(spacing: 5) {
                        Image(systemName: "list.bullet")
                        Text("Turn List")
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.white.opacity(0.1)))
                }
                .buttonStyle(.plain)
                
                Button(action: {
                    vm.navManager.downloadOfflineMapForArea(center: vm.locationManager.effectiveCoordinate, radiusMiles: 5.0) { summary in
                        vm.showToast("Offline Map Ready: \(summary)")
                    }
                }) {
                    HStack(spacing: 5) {
                        Image(systemName: vm.navManager.isDownloadingOfflineMap ? "arrow.down.circle.dotted" : "arrow.down.doc.fill")
                        Text(vm.navManager.isDownloadingOfflineMap ? "Caching..." : "Offline")
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundColor(CockpitTheme.neonGreen)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.white.opacity(0.1)))
                }
                .buttonStyle(.plain)
                
                Spacer(minLength: 0)
            }
            
            // Primary Action Row: Cancel + Let's Ride!
            HStack(spacing: 10) {
                Button(action: {
                    vm.cancelRoutePreview()
                }) {
                    Text("Cancel")
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 16)
                        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.15)))
                }
                .buttonStyle(.plain)
                
                Button(action: {
                    vm.confirmRoutePreviewAndRide()
                }) {
                    HStack(spacing: 8) {
                        Image(systemName: "bicycle")
                            .font(.system(size: 20, weight: .black))
                        Text(vm.metricsManager.isRideActive ? "Update & Ride" : "Let's Ride")
                            .font(.system(size: 19, weight: .black, design: .rounded))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundColor(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(CockpitTheme.neonGreen))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(glassCardBackground(cornerRadius: 24))
    }
    
    private func routePreviewMetricChip(icon: String, label: String, value: String, tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .foregroundColor(.white.opacity(0.6))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(value)
                    .font(.system(size: 18, weight: .black, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.08)))
    }
    
    // MARK: - Case B: Focused Active Ride Overlay (Large Fonts, Split 54x54pt Docks, Zero Overlap)
    private var focusedRideOverlay: some View {
        VStack(spacing: 8) {
            VStack(spacing: 8) {
                if let dest = vm.navManager.currentDestination {
                    turnByTurnBanner(destination: dest)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                
                IsolatedUnifiedRideDataCard(
                    locationManager: vm.locationManager,
                    metricsManager: vm.metricsManager,
                    weatherManager: vm.weatherManager,
                    settings: vm.settings,
                    radioManager: vm.radioManager,
                    distanceStringToPartner: vm.distanceStringToPartner,
                    partnerRelativePosition: vm.partnerRelativePosition,
                    displayedPartnerBatteryPercent: vm.displayedPartnerBatteryPercent,
                    isPartnerExceedingDistanceAlert: vm.isPartnerExceedingDistanceAlert,
                    onFrameBothBikes: { vm.frameBothRidersOnMap() }
                )
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
            
            if vm.isDropPinModeActive {
                dropPinInstructionBanner
                    .padding(.horizontal, 12)
                    .transition(.scale.combined(with: .opacity))
            }
            
            Spacer(minLength: 4)
            
            // Unified Floating Dock (Right Side by Default, Flippable to Left Side in Settings)
            dockAligned {
                activeRideDock
            }
            
            Spacer(minLength: 4)
            
            IsolatedActiveRideBottomDeck(
                audioManager: vm.audioManager,
                metricsManager: vm.metricsManager,
                radioManager: vm.radioManager,
                settings: vm.settings,
                onRequestFinishRide: { isConfirmingFinishRide = true }
            )
            .padding(11)
            .background(glassCardBackground(cornerRadius: 24))
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
        }
    }
    
    // MARK: - Case C: Pre-Ride Explore Map Overlay (Large Search + Home/Work + Record)
    private var exploreMapOverlay: some View {
        VStack(spacing: 10) {
            VStack(spacing: 10) {
                if vm.metricsManager.isRideActive && vm.isFullHubExpandedDuringRide {
                    activeRideReturnBanner
                }
                
                // Search Bar
                Button(action: {
                    vm.openGeneralSearch()
                }) {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 19, weight: .bold))
                            .foregroundColor(CockpitTheme.neonCyan)
                        
                        Text(vm.navManager.currentDestination?.name ?? "Where to? Trail or address...")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(vm.navManager.currentDestination != nil ? .white : .white.opacity(0.76))
                            .lineLimit(1)
                        
                        Spacer()
                        
                        if vm.navManager.currentDestination != nil {
                            Button(action: {
                                vm.clearDestinationAndSync()
                            }) {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 20))
                                    .foregroundColor(.white.opacity(0.65))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .background(glassCardBackground(cornerRadius: 18))
                }
                .buttonStyle(.plain)
                
                // Home, Work & Quick Status Row
                HStack(spacing: 8) {
                    Button(action: {
                        vm.navigateHome()
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: vm.navManager.homeBase != nil ? "house.fill" : "house.badge.plus")
                            Text("Home")
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(vm.navManager.homeBase != nil ? .black : CockpitTheme.neonAmber)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 10)
                        .background(
                            Group {
                                if vm.navManager.homeBase != nil {
                                    Capsule().fill(CockpitTheme.neonAmber)
                                } else {
                                    Capsule().stroke(CockpitTheme.neonAmber.opacity(0.65), lineWidth: 1.2)
                                        .background(Capsule().fill(CockpitTheme.deepGlass))
                                }
                            }
                        )
                    }
                    .buttonStyle(.plain)
                    
                    Button(action: {
                        vm.navigateWork()
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: "briefcase.fill")
                            Text("Work")
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(vm.navManager.workBase != nil ? .black : CockpitTheme.neonCyan)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 10)
                        .background(
                            Group {
                                if vm.navManager.workBase != nil {
                                    Capsule().fill(CockpitTheme.neonCyan)
                                } else {
                                    Capsule().stroke(CockpitTheme.neonCyan.opacity(0.65), lineWidth: 1.2)
                                        .background(Capsule().fill(CockpitTheme.deepGlass))
                                }
                            }
                        )
                    }
                    .buttonStyle(.plain)
                    
                    // Partner Status Chip -> Opens Partners Tab
                    Button(action: {
                        vm.selectedTab = .partners
                    }) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(vm.radioManager.isPaired ? CockpitTheme.neonGreen : (vm.radioManager.discoveredRiders.isEmpty ? Color.white.opacity(0.45) : CockpitTheme.neonCyan))
                                .frame(width: 8, height: 8)
                            Text(
                                vm.radioManager.isPaired
                                ? (vm.radioManager.connectedPartnerName ?? "Paired")
                                : (vm.radioManager.discoveredRiders.isEmpty ? "Solo" : "\(vm.radioManager.discoveredRiders.count) Nearby")
                            )
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundColor(vm.radioManager.isPaired ? CockpitTheme.neonGreen : .white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(glassCardBackground(cornerRadius: 18))
                    }
                    .buttonStyle(.plain)
                    
                    Spacer(minLength: 0)
                    
                    if vm.settings.showWeatherTemperature, let temp = vm.weatherManager.temperatureFahrenheit {
                        HStack(spacing: 5) {
                            Image(systemName: vm.weatherManager.weatherSymbolName)
                                .foregroundColor(CockpitTheme.neonAmber)
                            Text("\(temp)°F")
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 10)
                        .background(glassCardBackground(cornerRadius: 18))
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
            
            if vm.isDropPinModeActive {
                dropPinInstructionBanner
                    .padding(.horizontal, 12)
                    .transition(.scale.combined(with: .opacity))
            }
            
            Spacer(minLength: 8)
            
            dockAligned {
                exploreRightDock
            }
            
            Spacer(minLength: 8)
            
            // Bottom Pre-Ride Record / Return Pill sitting just above the 4-Tab Bar
            HStack(spacing: 10) {
                if vm.metricsManager.isRideActive {
                    Button(action: {
                        vm.toggleFullHubDuringRide(false)
                    }) {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.uturn.backward.circle.fill")
                                .font(.system(size: 20, weight: .black))
                            Text("Return to Active Ride")
                                .font(.system(size: 19, weight: .black, design: .rounded))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(CockpitTheme.neonGreen))
                        .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
                    }
                    .buttonStyle(.plain)
                } else {
                    Button(action: {
                        vm.startOrEndRide()
                    }) {
                        HStack(spacing: 9) {
                            Image(systemName: "record.circle.fill")
                                .font(.system(size: 20, weight: .black))
                            Text("Start Ride")
                                .font(.system(size: 19, weight: .black, design: .rounded))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(CockpitTheme.neonGreen))
                        .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
                    }
                    .buttonStyle(.plain)
                    
                    if vm.radioManager.isPaired {
                        Button(action: {
                            let nextMode: IntercomOperatingMode = vm.audioManager.isOpenMicEnabled ? .pushToTalk : .liveBikeCall
                            vm.audioManager.setIntercomOperatingMode(nextMode)
                        }) {
                            HStack(spacing: 6) {
                                Image(systemName: vm.audioManager.isOpenMicEnabled ? "phone.wave.2.fill" : "walkietalkie.fill")
                                Text(vm.audioManager.isOpenMicEnabled ? "Live Call" : "PTT Ready")
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .font(.system(size: 15, weight: .heavy, design: .rounded))
                            .foregroundColor(vm.audioManager.isOpenMicEnabled ? .black : .white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 16)
                            .background(
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .fill(vm.audioManager.isOpenMicEnabled ? CockpitTheme.neonCyan : CockpitTheme.deepGlass)
                                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(CockpitTheme.cardBorder, lineWidth: 1))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 84)
        }
    }
    
    // MARK: - Embedded Full-Screen Tabs (Partners, Logbook, Settings)
    private var embeddedTabContainer: some View {
        VStack(spacing: 0) {
            if vm.metricsManager.isRideActive && vm.isFullHubExpandedDuringRide {
                activeRideReturnBanner
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color(UIColor.systemGroupedBackground))
            }
            
            Group {
                switch vm.selectedTab {
                case .partners:
                    PairingAndAudioSheet(
                        vm: vm,
                        radioManager: vm.radioManager,
                        audioManager: vm.audioManager,
                        isEmbeddedInTab: true
                    )
                case .logbook:
                    RideLogbookSheet(
                        vm: vm,
                        metricsManager: vm.metricsManager,
                        isEmbeddedInTab: true
                    )
                case .settings:
                    SettingsAndGarageSheet(
                        vm: vm,
                        radioManager: vm.radioManager,
                        audioManager: vm.audioManager,
                        metricsManager: vm.metricsManager,
                        isEmbeddedInTab: true
                    )
                case .map:
                    EmptyView()
                }
            }
            .padding(.bottom, 78)
        }
        .background(Color(UIColor.systemGroupedBackground).ignoresSafeArea())
    }
    
    private var activeRideReturnBanner: some View {
        Button(action: {
            vm.toggleFullHubDuringRide(false)
        }) {
            HStack(spacing: 8) {
                Circle()
                    .fill(Color.black)
                    .frame(width: 9, height: 9)
                Text("ACTIVE RIDE • \(vm.metricsManager.formattedMovingTime) • \(String(format: "%.2f mi", vm.metricsManager.totalDistanceMiles))")
                    .font(.system(size: 15, weight: .black, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer()
                Text("Return")
                    .font(.system(size: 15, weight: .black, design: .rounded))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .black))
            }
            .foregroundColor(.black)
            .padding(.horizontal, 15)
            .padding(.vertical, 13)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(CockpitTheme.neonGreen))
            .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
    }
    
    // MARK: - 4-Tab Bottom Navigation Bar (Explore & Full Hub Mode Only)
    private var bottomTabBar: some View {
        HStack(spacing: 4) {
            ForEach(AppTab.allCases) { tab in
                let isSelected = vm.selectedTab == tab
                Button(action: {
                    vm.selectedTab = tab
                }) {
                    VStack(spacing: 4) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: iconForTab(tab))
                                .font(.system(size: 21, weight: .bold))
                            if tab == .partners && (vm.radioManager.isPaired || !vm.radioManager.discoveredRiders.isEmpty) {
                                Circle()
                                    .fill(vm.radioManager.isPaired ? CockpitTheme.neonGreen : CockpitTheme.neonCyan)
                                    .frame(width: 8, height: 8)
                                    .offset(x: 5, y: -2)
                            }
                        }
                        Text(tab.rawValue)
                            .font(.system(size: 12, weight: .heavy, design: .rounded))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundColor(isSelected ? .black : .white.opacity(0.8))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(isSelected ? CockpitTheme.neonCyan : Color.clear)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .background(glassCardBackground(cornerRadius: 22))
    }
    
    private func iconForTab(_ tab: AppTab) -> String {
        switch tab {
        case .map: return "map.fill"
        case .partners: return "person.2.wave.2.fill"
        case .logbook: return "clock.arrow.circlepath"
        case .settings: return "gearshape.fill"
        }
    }
    
    // MARK: - Turn-by-Turn & Multi-Stop Ride Plan Banner (Daylight-Legible Handlebar Sizing)
    private func turnByTurnBanner(destination: NavDestination) -> some View {
        HStack(spacing: 10) {
            Button(action: {
                vm.isRouteStepsSheetPresented = true
            }) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(vm.navManager.isReverseBreadcrumbActive ? CockpitTheme.neonAmber.opacity(0.24) : CockpitTheme.neonCyan.opacity(0.24))
                            .frame(width: 52, height: 52)
                        
                        Image(systemName: vm.navManager.isReverseBreadcrumbActive ? "arrow.uturn.backward" : "location.north.line.fill")
                            .font(.system(size: 25, weight: .bold))
                            .foregroundColor(vm.navManager.isReverseBreadcrumbActive ? CockpitTheme.neonAmber : CockpitTheme.neonCyan)
                    }
                    
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            if vm.navManager.isOffCourse {
                                Text("OFF COURSE")
                                    .font(.system(size: 12, weight: .black, design: .rounded))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(CockpitTheme.neonCoral))
                            } else if vm.navManager.ridePlanStops.count > 1 {
                                Text("STOP \(vm.navManager.activeStopIndex + 1)/\(vm.navManager.ridePlanStops.count)")
                                    .font(.system(size: 12, weight: .black, design: .rounded))
                                    .foregroundColor(.black)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(CockpitTheme.neonAmber))
                            }
                            if let stepDist = vm.navManager.nextStepDistance {
                                Text(stepDist)
                                    .font(.system(size: 24, weight: .black, design: .rounded))
                                    .foregroundColor(vm.navManager.isOffCourse ? CockpitTheme.neonCoral : CockpitTheme.neonCyan)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            Spacer(minLength: 4)
                            if let remMiles = vm.navManager.remainingDistanceMiles {
                                let etaText = vm.navManager.estimatedTimeMinutes != nil ? String(format: " • %.0fm", vm.navManager.estimatedTimeMinutes!) : ""
                                Text(String(format: "%.1f mi%@", remMiles, etaText))
                                    .font(.system(size: 14, weight: .heavy, design: .rounded))
                                    .foregroundColor(.white.opacity(0.88))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                            }
                        }
                        
                        Text(vm.navManager.isOffCourse ? "⚠️ Off course — recalculating route..." : (vm.navManager.nextStepInstruction ?? "Follow route to \(destination.name)"))
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .foregroundColor(vm.navManager.isOffCourse ? CockpitTheme.neonCoral : .white)
                            .lineLimit(2)
                            .minimumScaleFactor(0.85)
                    }
                    
                    Spacer(minLength: 2)
                }
            }
            .buttonStyle(.plain)
            
            // Next Stop Button (when on a Multi-Stop Ride Plan)
            if vm.navManager.ridePlanStops.count > 1 && (vm.navManager.activeStopIndex + 1) < vm.navManager.ridePlanStops.count {
                Button(action: {
                    vm.advanceToNextRidePlanStop()
                }) {
                    Image(systemName: "forward.end.circle.fill")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundColor(CockpitTheme.neonAmber)
                        .frame(width: 44, height: 44)
                }
            }
            
            Button(action: {
                vm.clearDestinationAndSync()
            }) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundColor(.white.opacity(0.7))
                    .frame(width: 44, height: 44)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(glassCardBackground(cornerRadius: 20))
    }
    
    // MARK: - Mode-Specific Glove-Friendly Floating Map Docks (Configurable Right / Left Side)
    private func dockAligned<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack {
            if vm.settings.mapControlsSide == .right {
                Spacer()
                content()
            } else {
                content()
                Spacer()
            }
        }
        .padding(.horizontal, 12)
    }
    
    private var zoomRockerButtons: some View {
        VStack(spacing: 0) {
            Button(action: { vm.zoomInMap() }) {
                Image(systemName: "plus")
                    .font(.system(size: 23, weight: .bold))
                    .foregroundColor(CockpitTheme.neonCyan)
                    .frame(width: 52, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            
            Rectangle()
                .fill(Color.white.opacity(0.16))
                .frame(width: 34, height: 1)
            
            Button(action: { vm.zoomOutMap() }) {
                Image(systemName: "minus")
                    .font(.system(size: 23, weight: .bold))
                    .foregroundColor(CockpitTheme.neonCyan)
                    .frame(width: 52, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
    
    private var routePreviewRightDock: some View {
        VStack(spacing: 6) {
            zoomRockerButtons
            floatingDockButton(icon: "arrow.up.left.and.down.right.magnifyingglass", label: "Fit", tint: CockpitTheme.neonGreen, width: 52, height: 48, iconSize: 20) {
                if !vm.navManager.routeCoordinates.isEmpty {
                    vm.frameCoordinatesOnMap(vm.navManager.routeCoordinates)
                } else if let dest = vm.navManager.currentDestination {
                    vm.frameDestination(dest)
                }
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 6)
        .background(glassCardBackground(cornerRadius: 24))
    }
    
    private var exploreRightDock: some View {
        VStack(spacing: 5) {
            zoomRockerButtons
            floatingDockButton(
                icon: vm.settings.followHeadingMode ? "location.north.line.fill" : "safari.fill",
                label: vm.settings.followHeadingMode ? "Head" : "North",
                tint: CockpitTheme.neonCyan,
                isActive: vm.settings.followHeadingMode,
                width: 52,
                height: 46,
                iconSize: 20
            ) {
                vm.toggleHeadingFollowMode()
            }
            floatingDockButton(
                icon: "location.fill",
                label: "Center",
                tint: CockpitTheme.neonGreen,
                width: 52,
                height: 46,
                iconSize: 20
            ) {
                vm.recenterOnUser()
            }
            floatingDockButton(
                icon: vm.isDropPinModeActive ? "mappin.slash" : "mappin.and.ellipse",
                label: "Pin",
                tint: vm.isDropPinModeActive ? CockpitTheme.neonCoral : .white,
                isActive: vm.isDropPinModeActive,
                width: 52,
                height: 46,
                iconSize: 20
            ) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
                    vm.isDropPinModeActive.toggle()
                }
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 6)
        .background(glassCardBackground(cornerRadius: 24))
    }
    
    private var activeRideDock: some View {
        VStack(spacing: 3) {
            zoomRockerButtons
            floatingDockButton(
                icon: vm.settings.followHeadingMode ? "location.north.line.fill" : "safari.fill",
                label: vm.settings.followHeadingMode ? "Head" : "North",
                tint: CockpitTheme.neonCyan,
                isActive: vm.settings.followHeadingMode,
                width: 52,
                height: 44,
                iconSize: 20
            ) {
                vm.toggleHeadingFollowMode()
            }
            floatingDockButton(
                icon: "location.fill",
                label: "Center",
                tint: CockpitTheme.neonGreen,
                width: 52,
                height: 44,
                iconSize: 20
            ) {
                vm.recenterOnUser()
            }
            floatingDockButton(
                icon: "plus.circle.fill",
                label: "+ Stop",
                tint: CockpitTheme.neonAmber,
                width: 52,
                height: 44,
                iconSize: 20
            ) {
                vm.openAddStopSearch()
            }
            if vm.radioManager.isPaired && vm.settings.showQuickAlertButton {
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
                            .font(.system(size: 20, weight: .bold))
                            .foregroundColor(CockpitTheme.neonAmber)
                        Text("Alert")
                            .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                            .foregroundColor(.white.opacity(0.85))
                            .lineLimit(1)
                    }
                    .frame(width: 52, height: 44)
                }
            }
            floatingDockButton(
                icon: "square.grid.2x2.fill",
                label: "Hub",
                tint: CockpitTheme.neonCyan,
                width: 52,
                height: 44,
                iconSize: 19
            ) {
                vm.toggleFullHubDuringRide(true)
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 5)
        .background(glassCardBackground(cornerRadius: 24))
    }
    
    private func floatingDockButton(
        icon: String,
        label: String,
        tint: Color,
        isActive: Bool = false,
        width: CGFloat = 52,
        height: CGFloat = 46,
        iconSize: CGFloat = 20,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: iconSize, weight: .bold))
                    .foregroundColor(isActive ? .black : tint)
                if !label.isEmpty {
                    Text(label)
                        .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                        .foregroundColor(isActive ? .black.opacity(0.85) : .white.opacity(0.85))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .frame(width: width, height: height)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isActive ? tint : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }
    
    // MARK: - Helper Overlays
    private func toastPill(text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "bolt.horizontal.circle.fill")
                .foregroundColor(CockpitTheme.neonCyan)
            Text(text)
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.85)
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

private struct IsolatedUnifiedRideDataCard: View {
    @ObservedObject var locationManager: LocationManager
    @ObservedObject var metricsManager: RideMetricsManager
    @ObservedObject var weatherManager: WeatherAndDaylightManager
    @ObservedObject var settings: AppSettingsManager
    @ObservedObject var radioManager: MultipeerRadioManager
    let distanceStringToPartner: String
    let partnerRelativePosition: String
    let displayedPartnerBatteryPercent: Int?
    let isPartnerExceedingDistanceAlert: Bool
    let onFrameBothBikes: () -> Void
    
    @State private var pageIndex: Int = 0
    
    private var pageHintTitle: String {
        switch pageIndex {
        case 0: return "Tap for Climb & Weather"
        case 1: return "Climb & Pace"
        default: return "Sunset & Wind"
        }
    }
    
    var body: some View {
        VStack(spacing: 8) {
            // 3 Generous Big-Text Columns (1-Tap or Swipe between Core Ride, Climb & Pace, Daylight & Weather)
            if pageIndex == 0 {
                HStack(spacing: 0) {
                    VStack(spacing: 2) {
                        Text("SPEED")
                            .font(.system(size: 11, weight: .heavy, design: .rounded))
                            .foregroundColor(CockpitTheme.neonCyan)
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text(String(format: "%.1f", locationManager.currentSpeedMph))
                                .font(.system(size: 32, weight: .black, design: .rounded))
                                .foregroundColor(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .contentTransition(.numericText())
                            Text("MPH")
                                .font(.system(size: 11, weight: .heavy, design: .rounded))
                                .foregroundColor(.white.opacity(0.65))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    
                    clusterDivider
                    
                    VStack(spacing: 2) {
                        Text("DISTANCE")
                            .font(.system(size: 11, weight: .heavy, design: .rounded))
                            .foregroundColor(.white.opacity(0.65))
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text(String(format: "%.2f", metricsManager.totalDistanceMiles))
                                .font(.system(size: 26, weight: .black, design: .rounded))
                                .foregroundColor(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .contentTransition(.numericText())
                            Text("MI")
                                .font(.system(size: 11, weight: .heavy, design: .rounded))
                                .foregroundColor(.white.opacity(0.65))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    
                    clusterDivider
                    
                    let timerAlertColor: Color = (metricsManager.isAutoPaused || metricsManager.isPaused) ? CockpitTheme.neonAmber : .white
                    VStack(spacing: 2) {
                        Text(metricsManager.isAutoPaused ? "AUTO-PAUSE" : (metricsManager.isPaused ? "PAUSED" : "TIME"))
                            .font(.system(size: 11, weight: .heavy, design: .rounded))
                            .foregroundColor(timerAlertColor == .white ? .white.opacity(0.65) : timerAlertColor)
                        Text(metricsManager.formattedMovingTime)
                            .font(.system(size: 26, weight: .black, design: .rounded))
                            .foregroundColor(timerAlertColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .contentTransition(.numericText())
                    }
                    .frame(maxWidth: .infinity)
                }
            } else if pageIndex == 1 {
                HStack(spacing: 0) {
                    VStack(spacing: 2) {
                        Text("ELEVATION")
                            .font(.system(size: 11, weight: .heavy, design: .rounded))
                            .foregroundColor(.white.opacity(0.65))
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text(String(format: "%.0f", locationManager.currentAltitudeFeet))
                                .font(.system(size: 24, weight: .black, design: .rounded))
                                .foregroundColor(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                            Text("FT")
                                .font(.system(size: 11, weight: .heavy, design: .rounded))
                                .foregroundColor(.white.opacity(0.65))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    
                    clusterDivider
                    
                    let grade = locationManager.currentGradePercent
                    let gradeColor = grade >= 2.5 ? CockpitTheme.neonAmber : (grade <= -2.5 ? CockpitTheme.neonCyan : CockpitTheme.neonGreen)
                    VStack(spacing: 2) {
                        Text("GRADE")
                            .font(.system(size: 11, weight: .heavy, design: .rounded))
                            .foregroundColor(.white.opacity(0.65))
                        Text(String(format: "%+.1f%%", grade))
                            .font(.system(size: 26, weight: .black, design: .rounded))
                            .foregroundColor(gradeColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: .infinity)
                    
                    clusterDivider
                    
                    VStack(spacing: 2) {
                        Text("AVG / MAX")
                            .font(.system(size: 11, weight: .heavy, design: .rounded))
                            .foregroundColor(.white.opacity(0.65))
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text(String(format: "%.1f/%.0f", metricsManager.averageSpeedMph, metricsManager.maxSpeedMph))
                                .font(.system(size: 21, weight: .black, design: .rounded))
                                .foregroundColor(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                            Text("MPH")
                                .font(.system(size: 10, weight: .heavy, design: .rounded))
                                .foregroundColor(.white.opacity(0.65))
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                
                if settings.showLiveGradeAndElevationChart && metricsManager.liveElevationProfileFeet.count >= 2 {
                    HStack(spacing: 10) {
                        Text(String(format: "+%.0f ft climb", metricsManager.elevationGainFeet))
                            .font(.system(size: 13, weight: .black, design: .rounded))
                            .foregroundColor(CockpitTheme.neonGreen)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        
                        ElevationProfileSparklineView(samples: metricsManager.liveElevationProfileFeet)
                            .frame(height: 24)
                    }
                }
            } else {
                HStack(spacing: 0) {
                    let mins = weatherManager.minutesUntilSunset ?? 120
                    let sunsetTint: Color = mins <= 25 ? CockpitTheme.neonCoral : (mins <= 60 ? CockpitTheme.neonAmber : CockpitTheme.neonCyan)
                    VStack(spacing: 2) {
                        Text("SUNSET")
                            .font(.system(size: 11, weight: .heavy, design: .rounded))
                            .foregroundColor(.white.opacity(0.65))
                        Text(weatherManager.sunsetTimeFormatted)
                            .font(.system(size: 22, weight: .black, design: .rounded))
                            .foregroundColor(sunsetTint)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Text("Heading \(locationManager.cardinalHeading)")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundColor(.white.opacity(0.72))
                    }
                    .frame(maxWidth: .infinity)
                    
                    clusterDivider
                    
                    VStack(spacing: 2) {
                        Text("TEMP")
                            .font(.system(size: 11, weight: .heavy, design: .rounded))
                            .foregroundColor(.white.opacity(0.65))
                        Text(weatherManager.temperatureFahrenheit != nil ? "\(weatherManager.temperatureFahrenheit!)°F" : "--°F")
                            .font(.system(size: 26, weight: .black, design: .rounded))
                            .foregroundColor(CockpitTheme.neonAmber)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: .infinity)
                    
                    clusterDivider
                    
                    let isTailwind = weatherManager.relativeWindSummary.contains("Tailwind")
                    let isHeadwind = weatherManager.relativeWindSummary.contains("Headwind")
                    let windColor: Color = isTailwind ? CockpitTheme.neonGreen : (isHeadwind ? CockpitTheme.neonCoral : CockpitTheme.neonCyan)
                    VStack(spacing: 2) {
                        Text("WIND")
                            .font(.system(size: 11, weight: .heavy, design: .rounded))
                            .foregroundColor(.white.opacity(0.65))
                        Text(weatherManager.relativeWindSummary)
                            .font(.system(size: 17, weight: .black, design: .rounded))
                            .foregroundColor(windColor)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            
            // Prominent Paired Partner Strip (ONLY shown when paired)
            if radioManager.isPaired {
                Button(action: onFrameBothBikes) {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(isPartnerExceedingDistanceAlert ? CockpitTheme.neonCoral : CockpitTheme.neonGreen)
                            .frame(width: 9, height: 9)
                        Text(distanceStringToPartner)
                            .font(.system(size: 15, weight: .black, design: .rounded))
                            .foregroundColor(isPartnerExceedingDistanceAlert ? CockpitTheme.neonCoral : CockpitTheme.neonGreen)
                        Text("• \(partnerRelativePosition)")
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                        if let batt = displayedPartnerBatteryPercent {
                            Text("• \(batt)%")
                                .font(.system(size: 14, weight: .black, design: .rounded))
                                .foregroundColor(batt <= 20 ? CockpitTheme.neonCoral : CockpitTheme.neonGreen)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.up.left.and.down.right.magnifyingglass")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.white.opacity(0.75))
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    .background(Capsule().fill(Color.white.opacity(0.11)))
                }
                .buttonStyle(.plain)
            }
            
            // Subtle Page Dots & Hint Footer
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { idx in
                    Circle()
                        .fill(idx == pageIndex ? CockpitTheme.neonCyan : Color.white.opacity(0.3))
                        .frame(width: idx == pageIndex ? 6 : 5, height: idx == pageIndex ? 6 : 5)
                }
                Text(pageHintTitle)
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundColor(.white.opacity(0.55))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.18)) {
                pageIndex = (pageIndex + 1) % 3
            }
        }
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    if value.translation.width < -24 {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            pageIndex = (pageIndex + 1) % 3
                        }
                    } else if value.translation.width > 24 {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            pageIndex = (pageIndex + 2) % 3
                        }
                    }
                }
        )
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(CockpitTheme.deepGlass)
                .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.ultraThinMaterial))
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(CockpitTheme.cardBorder, lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
        )
    }
    
    private var clusterDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.14))
            .frame(width: 1, height: 36)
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

private struct IsolatedActiveRideBottomDeck: View {
    @ObservedObject var audioManager: AudioIntercomManager
    @ObservedObject var metricsManager: RideMetricsManager
    @ObservedObject var radioManager: MultipeerRadioManager
    @ObservedObject var settings: AppSettingsManager
    let onRequestFinishRide: () -> Void
    
    var body: some View {
        VStack(spacing: 10) {
            if !radioManager.isPaired {
                // Solo Riding: Giant Glove-Friendly 58pt Buttons (Intercom UI hidden completely)
                HStack(spacing: 10) {
                    Button(action: {
                        metricsManager.togglePause()
                    }) {
                        HStack(spacing: 7) {
                            Image(systemName: metricsManager.isPaused ? "play.fill" : "pause.fill")
                                .font(.system(size: 18, weight: .black))
                            Text(metricsManager.isPaused ? "Resume" : "Pause")
                                .font(.system(size: 18, weight: .black, design: .rounded))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity, minHeight: 58)
                        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(CockpitTheme.neonAmber))
                    }
                    
                    if settings.showLapSplitButton {
                        Button(action: {
                            metricsManager.recordManualLapSplit()
                        }) {
                            HStack(spacing: 5) {
                                Image(systemName: "flag.fill")
                                    .font(.system(size: 16, weight: .black))
                                Text("+ Lap")
                                    .font(.system(size: 17, weight: .black, design: .rounded))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .foregroundColor(.black)
                            .padding(.horizontal, 18)
                            .frame(minHeight: 58)
                            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(CockpitTheme.neonCyan))
                        }
                    }
                    
                    Button(action: onRequestFinishRide) {
                        HStack(spacing: 6) {
                            Image(systemName: "flag.checkered")
                                .font(.system(size: 18, weight: .black))
                            Text("Finish")
                                .font(.system(size: 18, weight: .black, design: .rounded))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, minHeight: 58)
                        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(CockpitTheme.neonCoral))
                    }
                }
            } else {
                // Paired Riding: Compact 48pt Ride Controls (fits all 5 controls inside 393pt screens) + Giant 68pt Tactical Intercom Bar
                HStack(spacing: 6) {
                    Button(action: {
                        metricsManager.togglePause()
                    }) {
                        Image(systemName: metricsManager.isPaused ? "play.fill" : "pause.fill")
                            .font(.system(size: 19, weight: .black))
                            .foregroundColor(.black)
                            .frame(width: 48, height: 48)
                            .background(Circle().fill(CockpitTheme.neonAmber))
                    }
                    
                    if settings.showLapSplitButton {
                        Button(action: {
                            metricsManager.recordManualLapSplit()
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "flag.fill")
                                Text("Lap")
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .font(.system(size: 14, weight: .black, design: .rounded))
                            .foregroundColor(.black)
                            .padding(.horizontal, 10)
                            .frame(height: 48)
                            .background(Capsule().fill(CockpitTheme.neonCyan))
                        }
                    }
                    
                    Button(action: onRequestFinishRide) {
                        HStack(spacing: 4) {
                            Image(systemName: "flag.checkered")
                            Text("Finish")
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .font(.system(size: 14, weight: .black, design: .rounded))
                        .foregroundColor(.white)
                        .padding(.horizontal, 11)
                        .frame(height: 48)
                        .background(Capsule().fill(CockpitTheme.neonCoral))
                    }
                    
                    Spacer(minLength: 2)
                    
                    if audioManager.hasLastPartnerMessageToReplay {
                        Button(action: {
                            audioManager.replayLastPartnerVoiceMessage()
                        }) {
                            Image(systemName: "gobackward")
                                .font(.system(size: 19, weight: .black))
                                .foregroundColor(.black)
                                .frame(width: 48, height: 48)
                                .background(Circle().fill(CockpitTheme.neonAmber))
                                .accessibilityLabel("Replay last partner message")
                        }
                    }
                    
                    // Mode Switcher: PTT vs Live Call
                    Button(action: {
                        let nextMode: IntercomOperatingMode = audioManager.isOpenMicEnabled ? .pushToTalk : .liveBikeCall
                        audioManager.setIntercomOperatingMode(nextMode)
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: audioManager.isOpenMicEnabled ? "phone.wave.2.fill" : "walkietalkie.fill")
                            Text(audioManager.isOpenMicEnabled ? "Live" : "PTT")
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .font(.system(size: 14, weight: .black, design: .rounded))
                        .foregroundColor(audioManager.isOpenMicEnabled ? .black : .white)
                        .padding(.horizontal, 11)
                        .frame(height: 48)
                        .background(
                            Capsule()
                                .fill(audioManager.isOpenMicEnabled ? CockpitTheme.neonGreen : Color.white.opacity(0.16))
                        )
                    }
                }
                
                tacticalPushToTalkBar
            }
        }
    }
    
    private var tacticalPushToTalkBar: some View {
        let isTransmitting = audioManager.isPushToTalkPressed || (audioManager.isOpenMicEnabled && !audioManager.isMuted)
        let isPlayingTestOrIncoming = audioManager.isPlayingBackAudio || audioManager.isReceivingPartnerVoice
        
        let barColor: Color = {
            if audioManager.isPushToTalkPressed {
                return CockpitTheme.neonCoral
            } else if isPlayingTestOrIncoming {
                return CockpitTheme.neonGreen
            } else if audioManager.isOpenMicEnabled {
                return audioManager.isMuted ? CockpitTheme.neonCoral.opacity(0.70) : CockpitTheme.neonGreen.opacity(0.90)
            } else {
                return CockpitTheme.neonCyan.opacity(0.24)
            }
        }()
        
        let useDarkText = (isPlayingTestOrIncoming || (audioManager.isOpenMicEnabled && !audioManager.isMuted)) && !audioManager.isPushToTalkPressed
        
        return ZStack {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(barColor)
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(
                            (isTransmitting || isPlayingTestOrIncoming) ? Color.white.opacity(0.75) : CockpitTheme.neonCyan.opacity(0.6),
                            lineWidth: (isTransmitting || isPlayingTestOrIncoming) ? 2.2 : 1.4
                        )
                )
            
            HStack(spacing: 12) {
                HStack(spacing: 3) {
                    ForEach(0..<audioManager.audioBands.count, id: \.self) { idx in
                        let level = CGFloat(audioManager.audioBands[idx])
                        Capsule()
                            .fill(useDarkText ? Color.black : (isTransmitting ? Color.white : CockpitTheme.neonCyan))
                            .frame(width: 3.5, height: (isTransmitting || isPlayingTestOrIncoming) ? max(10, level * 36) : 12)
                    }
                }
                .frame(height: 36)
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(pttHeadlineText)
                        .font(.system(size: 17, weight: .black, design: .rounded))
                        .foregroundColor(useDarkText ? .black : .white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    
                    Text(pttSubtitleText)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundColor(useDarkText ? .black.opacity(0.8) : .white.opacity(0.82))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                
                Spacer()
                
                Image(systemName: isPlayingTestOrIncoming ? "speaker.wave.3.fill" : (audioManager.isOpenMicEnabled ? (audioManager.isMuted ? "mic.slash.circle.fill" : "phone.circle.fill") : "mic.circle.fill"))
                    .font(.system(size: 28, weight: .bold))
                    .foregroundColor(useDarkText ? .black : .white)
            }
            .padding(.horizontal, 14)
        }
        .frame(height: 68)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if !audioManager.isOpenMicEnabled && settings.pttTriggerStyle == .holdToTalk {
                        if !audioManager.isPushToTalkPressed {
                            audioManager.beginPushToTalk()
                        }
                    }
                }
                .onEnded { _ in
                    if audioManager.isOpenMicEnabled {
                        audioManager.toggleCallMute()
                    } else if settings.pttTriggerStyle == .tapToLatch {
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
                return "TALKING HANDS-FREE"
            } else if radioManager.isPaired, let partner = radioManager.connectedPartnerName {
                return "TALKING TO \(partner.uppercased())"
            } else {
                return "MIC LIVE"
            }
        } else if audioManager.isReceivingPartnerVoice {
            return "\(radioManager.connectedPartnerName?.uppercased() ?? "PARTNER") SPEAKING"
        } else if audioManager.isPlayingBackAudio {
            return "REPLAYING VOICE"
        } else if audioManager.isOpenMicEnabled {
            if audioManager.isMuted {
                return "MUTED • TAP TO UNMUTE"
            }
            return audioManager.isVoiceGateOpen ? "TRANSMITTING VOICE" : "LIVE CALL ACTIVE"
        } else {
            return settings.pttTriggerStyle == .tapToLatch ? "1-TAP TO TALK" : "HOLD TO TALK"
        }
    }
    
    private var pttSubtitleText: String {
        if audioManager.isPushToTalkPressed {
            if audioManager.isLatchedHandsFreePTT {
                return "Tap bar or pause 0.6s to stop"
            }
            return "Streaming live • Release to stop"
        } else if audioManager.isReceivingPartnerVoice {
            return "Incoming • \(audioManager.audioRouteDescription)"
        } else if audioManager.isPlayingBackAudio {
            return "Playing • \(audioManager.audioRouteDescription)"
        } else if audioManager.isOpenMicEnabled {
            if audioManager.isMuted {
                return "Mic OFF • \(audioManager.audioRouteDescription)"
            }
            return "Tap bar to Mute • \(audioManager.audioRouteDescription)"
        } else {
            return "Mic OFF • \(audioManager.audioRouteDescription)"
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

struct WorkBaseMapMarker: View {
    var body: some View {
        VStack(spacing: 2) {
            ZStack {
                Circle()
                    .fill(CockpitTheme.neonCyan)
                    .frame(width: 32, height: 32)
                    .shadow(radius: 4)
                Image(systemName: "briefcase.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.black)
            }
            Text("Work")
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

// MARK: - ⚙️ SETTINGS, HOME/WORK ADDRESS & MAINTENANCE GARAGE SHEET
struct SettingsAndGarageSheet: View {
    @ObservedObject var vm: BikeSyncViewModel
    @ObservedObject var radioManager: MultipeerRadioManager
    @ObservedObject var audioManager: AudioIntercomManager
    @ObservedObject var metricsManager: RideMetricsManager
    var isEmbeddedInTab: Bool = false
    @Environment(\.dismiss) private var dismiss
    @State private var isEditingHomeAddress = false
    @State private var isEditingWorkAddress = false
    @State private var isAddingFavoritePlace = false
    @State private var editedBikeName: String = ""
    
    var body: some View {
        NavigationStack {
            List {
                // 1. HOME & WORK ADDRESS MAINTENANCE (Google Maps Style)
                Section {
                    if let home = vm.navManager.homeBase {
                        HStack(spacing: 12) {
                            Image(systemName: "house.circle.fill")
                                .font(.system(size: 30))
                                .foregroundColor(CockpitTheme.neonAmber)
                            
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Saved Home Address")
                                    .font(.system(size: 15, weight: .bold))
                                Text(home.subtitle)
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)
                            }
                            
                            Spacer()
                            
                            Button("Route") {
                                vm.navigateHome()
                                if !isEmbeddedInTab { dismiss() }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(CockpitTheme.neonAmber)
                            .foregroundColor(.black)
                        }
                        .padding(.vertical, 3)
                    }
                    
                    Button {
                        isEditingHomeAddress = true
                    } label: {
                        Label(vm.navManager.homeBase == nil ? "Set Home Street Address..." : "Change Home Street Address...", systemImage: "house.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(CockpitTheme.neonAmber)
                    }
                    
                    Button {
                        vm.setHomeBaseAsCurrentLocation()
                    } label: {
                        Label("Use Current GPS as Home", systemImage: "location.fill")
                            .font(.system(size: 14, weight: .medium))
                    }
                    
                    if vm.navManager.homeBase != nil {
                        Button(role: .destructive) {
                            vm.navManager.clearHomeBase()
                            vm.showToast("Home Cleared")
                        } label: {
                            Label("Clear Saved Home", systemImage: "trash")
                                .font(.system(size: 13))
                        }
                    }
                    
                    Divider()
                    
                    if let work = vm.navManager.workBase {
                        HStack(spacing: 12) {
                            Image(systemName: "briefcase.circle.fill")
                                .font(.system(size: 30))
                                .foregroundColor(CockpitTheme.neonCyan)
                            
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Saved Work Address")
                                    .font(.system(size: 15, weight: .bold))
                                Text(work.subtitle)
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)
                            }
                            
                            Spacer()
                            
                            Button("Route") {
                                vm.navigateWork()
                                if !isEmbeddedInTab { dismiss() }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(CockpitTheme.neonCyan)
                            .foregroundColor(.black)
                        }
                        .padding(.vertical, 3)
                    }
                    
                    Button {
                        isEditingWorkAddress = true
                    } label: {
                        Label(vm.navManager.workBase == nil ? "Set Work Street Address..." : "Change Work Street Address...", systemImage: "briefcase.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(CockpitTheme.neonCyan)
                    }
                    
                    Button {
                        vm.setWorkBaseAsCurrentLocation()
                    } label: {
                        Label("Use Current GPS as Work", systemImage: "location.fill")
                            .font(.system(size: 14, weight: .medium))
                    }
                    
                    if vm.navManager.workBase != nil {
                        Button(role: .destructive) {
                            vm.navManager.clearWorkBase()
                            vm.showToast("Work Cleared")
                        } label: {
                            Label("Clear Saved Work", systemImage: "trash")
                                .font(.system(size: 13))
                        }
                    }
                } header: {
                    Text("Home & Work Addresses")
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
                                    if !isEmbeddedInTab { dismiss() }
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
                        if isEmbeddedInTab {
                            vm.selectedTab = .partners
                        } else {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                vm.isPairingSheetPresented = true
                            }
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
                
                // 4. INTERCOM AUDIO, CALL MODE, HEADSET TESTING & MUSIC MIXING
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
                    
                    Picker("Intercom Mode", selection: Binding(
                        get: { vm.settings.intercomMode },
                        set: { audioManager.setIntercomOperatingMode($0) }
                    )) {
                        ForEach(IntercomOperatingMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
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
                    
                    Toggle("Headset Play/Pause Button Triggers PTT/Mute", isOn: $vm.settings.headsetButtonPTTEnabled)
                    
                    // Dedicated Headset & Microphone Test Controls (Moved from Main Screen into Settings!)
                    Button {
                        audioManager.runThreeSecondHeadsetMicTest()
                    } label: {
                        HStack {
                            Image(systemName: audioManager.isRunningSettingsMicTest ? "waveform.circle.fill" : "mic.badge.plus")
                                .foregroundColor(audioManager.isRunningSettingsMicTest ? CockpitTheme.neonCoral : CockpitTheme.neonGreen)
                            Text(audioManager.isRunningSettingsMicTest ? "Recording 3s Voice Test... Speak Now!" : "Test Microphone & Headset (3s Record & Playback)")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(audioManager.isRunningSettingsMicTest ? CockpitTheme.neonCoral : CockpitTheme.neonGreen)
                        }
                    }
                    
                    Button {
                        audioManager.runQuickSpeakerAndHeadsetTest()
                    } label: {
                        Label("Test Speaker & Headset Beep Tone", systemImage: "speaker.wave.3.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(CockpitTheme.neonCyan)
                    }
                    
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
                    
                    Toggle("Spoken Voice Alerts (Master)", isOn: $vm.settings.voicePromptsEnabled)
                    Toggle("Walkie-Talkie PTT Chirp Tone", isOn: $vm.settings.walkieChirpEnabled)
                } header: {
                    Text("Audio, Headset Testing & Live Call Setup")
                } footer: {
                    Text("Choose between Push-to-Talk (Walkie-Talkie) and Live Bike Call (hands-free phone-call mode with a fast 0.38s wind squelch and 1-tap Mute).")
                }
                
                // 5. RIDE WITH GPS STYLE NAVIGATION AUDIO PROMPTS & OFFLINE MAPS
                Section {
                    Toggle("Pre-Turn Advance Warning (250 ft before turn)", isOn: $vm.settings.navAdvanceTurnPromptEnabled)
                    Toggle("Final Turn Prompt (At the intersection)", isOn: $vm.settings.navFinalTurnPromptEnabled)
                    Toggle("Off-Course Warning Alert (> 180 ft off route)", isOn: $vm.settings.navOffCourseAlertEnabled)
                    Toggle("Automatic Rerouting When Off Course", isOn: $vm.settings.navAutoRerouteEnabled)
                    Toggle("Destination & Waypoint Arrival Prompts", isOn: $vm.settings.navArrivalPromptEnabled)
                    
                    Button {
                        vm.navManager.downloadOfflineMapForArea(center: vm.locationManager.effectiveCoordinate, radiusMiles: 5.0) { summary in
                            vm.showToast("Offline Map Ready: \(summary)")
                        }
                    } label: {
                        HStack {
                            Image(systemName: vm.navManager.isDownloadingOfflineMap ? "arrow.down.circle.dotted" : "arrow.down.doc.fill")
                                .foregroundColor(CockpitTheme.neonGreen)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(vm.navManager.isDownloadingOfflineMap ? "Downloading Offline Map Tiles (\(Int(vm.navManager.offlineMapDownloadProgress * 100))%)..." : "Download Offline Map (5-Mile Radius & Route)")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundColor(CockpitTheme.neonGreen)
                                if let cached = vm.navManager.lastCachedOfflineAreaSummary {
                                    Text(cached)
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                } else {
                                    Text("Pre-caches street & trail tiles for offline riding without cell coverage")
                                        .font(.system(size: 11))
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Navigation Audio Prompts & Offline Maps")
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
                    
                    Picker("Map Controls Menu Side", selection: $vm.settings.mapControlsSide) {
                        ForEach(MapControlsSide.allCases) { side in
                            Text(side.rawValue).tag(side)
                        }
                    }
                    
                    Toggle("Show Partner Alert Button on Map", isOn: $vm.settings.showQuickAlertButton)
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
                        if isEmbeddedInTab {
                            vm.selectedTab = .logbook
                        } else {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                vm.isLogbookSheetPresented = true
                            }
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
                if !isEmbeddedInTab {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            if !editedBikeName.isEmpty && editedBikeName != vm.radioManager.myRiderName {
                                vm.radioManager.updateRiderName(editedBikeName)
                            }
                            dismiss()
                        }
                    }
                }
            }
            .onDisappear {
                if !editedBikeName.isEmpty && editedBikeName != vm.radioManager.myRiderName {
                    vm.radioManager.updateRiderName(editedBikeName)
                }
            }
            .onAppear {
                editedBikeName = vm.radioManager.myRiderName
            }
            .sheet(isPresented: $isEditingHomeAddress) {
                AddressPickerSheet(
                    vm: vm,
                    title: "Set Home Address",
                    prompt: "Type your home street address..."
                ) { chosenDest in
                    vm.navManager.setHomeBaseFromAddress(chosenDest)
                    vm.showToast("Home Updated: \(chosenDest.name)")
                }
            }
            .sheet(isPresented: $isEditingWorkAddress) {
                AddressPickerSheet(
                    vm: vm,
                    title: "Set Work Address",
                    prompt: "Type your work street address..."
                ) { chosenDest in
                    vm.navManager.setWorkBaseFromAddress(chosenDest)
                    vm.showToast("Work Updated: \(chosenDest.name)")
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
                    
                    // Quick Actions: Home, Work, Pin Drop & Offline Map Download
                    Section("Home, Work & Offline Map") {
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
                                        Text("Route to Home")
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
                                    vm.selectedTab = .settings
                                    if vm.metricsManager.isRideActive {
                                        vm.isFullHubExpandedDuringRide = true
                                    }
                                }
                            }) {
                                Label("Set Up Your Home Address...", systemImage: "house.badge.plus")
                                    .foregroundColor(CockpitTheme.neonAmber)
                            }
                        }
                        
                        if let work = vm.navManager.workBase {
                            Button(action: {
                                vm.navigateWork()
                                dismiss()
                            }) {
                                HStack {
                                    Image(systemName: "briefcase.circle.fill")
                                        .font(.system(size: 24))
                                        .foregroundColor(CockpitTheme.neonCyan)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Route to Work")
                                            .font(.system(size: 15, weight: .bold))
                                            .foregroundColor(.primary)
                                        Text(work.subtitle)
                                            .font(.system(size: 12))
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Text("Go")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundColor(.black)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 5)
                                        .background(Capsule().fill(CockpitTheme.neonCyan))
                                }
                            }
                        } else {
                            Button(action: {
                                dismiss()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                    vm.selectedTab = .settings
                                    if vm.metricsManager.isRideActive {
                                        vm.isFullHubExpandedDuringRide = true
                                    }
                                }
                            }) {
                                Label("Set Up Your Work Address...", systemImage: "briefcase.fill")
                                    .foregroundColor(CockpitTheme.neonCyan)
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
                        
                        Button(action: {
                            vm.navManager.downloadOfflineMapForArea(center: vm.locationManager.effectiveCoordinate, radiusMiles: 5.0) { summary in
                                vm.showToast("Offline Map Ready: \(summary)")
                            }
                        }) {
                            HStack {
                                Image(systemName: vm.navManager.isDownloadingOfflineMap ? "arrow.down.circle.dotted" : "arrow.down.doc.fill")
                                    .foregroundColor(CockpitTheme.neonGreen)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(vm.navManager.isDownloadingOfflineMap ? "Caching Offline Map Tiles (\(Int(vm.navManager.offlineMapDownloadProgress * 100))%)..." : "Download Offline Map for Area & Route (5-Mi Radius)")
                                        .font(.system(size: 14, weight: .bold))
                                        .foregroundColor(CockpitTheme.neonGreen)
                                    if let cached = vm.navManager.lastCachedOfflineAreaSummary {
                                        Text(cached)
                                            .font(.system(size: 11))
                                            .foregroundColor(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    
                    // Recent Searches (with 1-Tap Clear Recent Searches)
                    if !vm.navManager.recentSearches.isEmpty && query.isEmpty {
                        Section {
                            ForEach(vm.navManager.recentSearches) { place in
                                HStack {
                                    Button {
                                        vm.selectDestinationAndSync(place, addToPlan: vm.isSearchAddStopMode)
                                        dismiss()
                                    } label: {
                                        HStack {
                                            Image(systemName: "clock.arrow.circlepath")
                                                .font(.system(size: 20))
                                                .foregroundColor(CockpitTheme.neonCyan)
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
                                            Text(vm.isSearchAddStopMode ? "+ Stop" : "Preview")
                                                .font(.system(size: 12, weight: .bold))
                                                .foregroundColor(.black)
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 5)
                                                .background(Capsule().fill(vm.isSearchAddStopMode ? CockpitTheme.neonAmber : CockpitTheme.neonCyan))
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .onDelete { offsets in
                                vm.navManager.removeRecentSearches(at: offsets)
                            }
                        } header: {
                            HStack {
                                Text("Recent Searches")
                                Spacer()
                                Button("Clear") {
                                    vm.navManager.clearRecentSearches()
                                }
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(CockpitTheme.neonCoral)
                            }
                        }
                    }
                    
                    // Saved Favorite Places
                    if !vm.navManager.savedPlaces.isEmpty && query.isEmpty {
                        Section("Saved Places & Trailheads") {
                            ForEach(vm.navManager.savedPlaces) { place in
                                Button {
                                    vm.selectDestinationAndSync(place, addToPlan: vm.isSearchAddStopMode)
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
                                        Text(vm.isSearchAddStopMode ? "+ Stop" : "Preview")
                                            .font(.system(size: 12, weight: .bold))
                                            .foregroundColor(.black)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(Capsule().fill(vm.isSearchAddStopMode ? CockpitTheme.neonAmber : CockpitTheme.neonCyan))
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
                                        Text(vm.isSearchAddStopMode ? "Add \"\(query)\" as Stop" : "Preview route to \"\(query)\"")
                                            .font(.system(size: 15, weight: .bold))
                                            .foregroundColor(.primary)
                                        Text(vm.isSearchAddStopMode ? "Finds best match and appends it to your ride plan" : "Previews cycling route on map before riding")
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
                                    vm.navManager.resolveSuggestionToDestination(item) { dest in
                                        vm.previewRouteToDestination(dest, addToPlan: vm.isSearchAddStopMode)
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
                                        
                                        Text(vm.isSearchAddStopMode ? "+ Stop" : "Preview")
                                            .font(.system(size: 12, weight: .bold, design: .rounded))
                                            .foregroundColor(.black)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(Capsule().fill(vm.isSearchAddStopMode ? CockpitTheme.neonAmber : CockpitTheme.neonCyan))
                                    }
                                }
                                .buttonStyle(.plain)
                                
                                if !vm.isSearchAddStopMode {
                                    // Add as Multi-Stop Waypoint Button
                                    Button {
                                        vm.navManager.resolveSuggestionToDestination(item) { dest in
                                            vm.previewRouteToDestination(dest, addToPlan: true)
                                        }
                                        dismiss()
                                    } label: {
                                        Text("+Stop")
                                            .font(.system(size: 11, weight: .bold, design: .rounded))
                                            .foregroundColor(CockpitTheme.neonAmber)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 5)
                                            .background(Capsule().stroke(CockpitTheme.neonAmber, lineWidth: 1))
                                    }
                                    .buttonStyle(.plain)
                                }
                                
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
            .navigationTitle(vm.isSearchAddStopMode ? "Add Stop to Ride" : "Where To?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .onAppear {
                isInputFocused = true
            }
            .onDisappear {
                vm.isSearchAddStopMode = false
            }
        }
    }
    
    private func executeDirectSearch(autoSelectFirst: Bool) {
        vm.navManager.performDirectSearch(
            query: query,
            near: vm.locationManager.effectiveCoordinate,
            autoSelectFirst: autoSelectFirst
        ) { dest in
            vm.previewRouteToDestination(dest, addToPlan: vm.isSearchAddStopMode)
            dismiss()
        }
    }
}

// MARK: - 👥 PARTNER PAIRING, SAVED PARTNERS & INTERCOM HUB SHEET
struct PairingAndAudioSheet: View {
    @ObservedObject var vm: BikeSyncViewModel
    @ObservedObject var radioManager: MultipeerRadioManager
    @ObservedObject var audioManager: AudioIntercomManager
    var isEmbeddedInTab: Bool = false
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
                            if isEmbeddedInTab { vm.selectedTab = .map } else { dismiss() }
                        } label: {
                            Label("Calibrate Side-by-Side Distance (Zero Out GPS Drift)", systemImage: "scope")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(CockpitTheme.neonCyan)
                        }
                        
                        Button {
                            vm.frameBothRidersOnMap()
                            if isEmbeddedInTab { vm.selectedTab = .map } else { dismiss() }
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
                                if isEmbeddedInTab { vm.selectedTab = .map } else { dismiss() }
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
                            if isEmbeddedInTab { vm.selectedTab = .map } else { dismiss() }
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
                if !isEmbeddedInTab {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            if !editedName.isEmpty && editedName != radioManager.myRiderName {
                                radioManager.updateRiderName(editedName)
                            }
                            dismiss()
                        }
                    }
                }
            }
            .onAppear {
                editedName = radioManager.myRiderName
            }
            .onDisappear {
                if !editedName.isEmpty && editedName != radioManager.myRiderName {
                    radioManager.updateRiderName(editedName)
                }
            }
            .alert(
                "Incoming Pairing Request",
                isPresented: Binding(
                    get: { !isEmbeddedInTab && radioManager.pendingInvitation != nil },
                    set: { _ in }
                ),
                presenting: radioManager.pendingInvitation
            ) { _ in
                Button("Accept & Pair") {
                    radioManager.respondToInvitation(accept: true)
                }
                Button("Decline", role: .cancel) {
                    radioManager.respondToInvitation(accept: false)
                }
            } message: { invite in
                Text("\(invite.riderName) wants to connect with you for live voice intercom and partner radar.")
            }
        }
    }
}

// MARK: - 🕒 RIDE HISTORY LOGBOOK SHEET
struct RideLogbookSheet: View {
    @ObservedObject var vm: BikeSyncViewModel
    @ObservedObject var metricsManager: RideMetricsManager
    var isEmbeddedInTab: Bool = false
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
                if !isEmbeddedInTab {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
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
