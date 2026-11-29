import SwiftUI
import MapKit

// MARK: - Brand Palette for iPhone 17 Pro Super Retina XDR
private enum CockpitTheme {
    static let neonCyan = Color(red: 0.0, green: 0.88, blue: 1.0)
    static let neonGreen = Color(red: 0.05, green: 0.92, blue: 0.52)
    static let neonCoral = Color(red: 1.0, green: 0.25, blue: 0.42)
    static let neonAmber = Color(red: 1.0, green: 0.75, blue: 0.10)
    static let deepGlass = Color(red: 0.05, green: 0.07, blue: 0.11).opacity(0.78)
    static let cardBorder = LinearGradient(
        colors: [Color.white.opacity(0.24), Color.white.opacity(0.05)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

public struct MainDashboardView: View {
    @StateObject private var vm = BikeSyncViewModel()
    
    public init() {}
    
    public var body: some View {
        ZStack {
            // 1. INTERACTIVE FULL-SCREEN MAP WITH PIN-DROP READER
            MapReader { proxy in
                Map(position: $vm.mapPosition) {
                    UserAnnotation()
                    
                    // Breadcrumb History Trail
                    if vm.navManager.breadcrumbs.count >= 2 {
                        MapPolyline(coordinates: vm.navManager.breadcrumbs)
                            .stroke(CockpitTheme.neonAmber.opacity(0.55), style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [6, 6]))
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
                    
                    // Destination Pin Annotation
                    if let dest = vm.navManager.currentDestination {
                        Annotation(dest.name, coordinate: dest.coordinate) {
                            DestinationMapMarker(name: dest.name)
                        }
                    }
                    
                    // Active Partner or Last Known Position
                    if let partner = vm.radioManager.partnerTelemetry, vm.radioManager.isPaired {
                        Annotation(partner.riderName, coordinate: partner.coordinate) {
                            PartnerMapMarker(
                                name: partner.riderName,
                                speedMph: partner.speedMph,
                                isTalking: partner.isTalking,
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
                .mapStyle(.standard(elevation: .realistic, emphasis: .automatic, pointsOfInterest: .including([.park, .restroom, .cafe])))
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
                    .padding(.trailing, 14)
            }
            
            // 3. TOP & BOTTOM COCKPIT OVERLAYS
            VStack(spacing: 8) {
                topCockpitStack
                    .padding(.horizontal, 14)
                    .padding(.top, 4)
                
                if let toast = vm.toastBannerMessage {
                    toastPill(text: toast)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                
                if vm.isDropPinModeActive {
                    dropPinInstructionBanner
                        .padding(.horizontal, 14)
                        .transition(.scale.combined(with: .opacity))
                }
                
                Spacer(minLength: 0)
                
                bottomControlDeck
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
            }
        }
        .sheet(isPresented: $vm.isSearchSheetPresented) {
            DestinationSearchSheet(vm: vm)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $vm.isPairingSheetPresented) {
            PairingAndAudioSheet(vm: vm)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $vm.metricsManager.lastRideSummary) { summary in
            RideSummarySheet(summary: summary) {
                vm.metricsManager.lastRideSummary = nil
            }
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
    }
    
    // MARK: - Top Cockpit Stack
    private var topCockpitStack: some View {
        VStack(spacing: 8) {
            // Turn-by-Turn Navigation Banner (Only visible when navigating)
            if let dest = vm.navManager.currentDestination {
                turnByTurnBanner(destination: dest)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            
            // Primary Speedometer & Partner Selector Row
            HStack(spacing: 10) {
                speedometerCard
                partnerRadarCard
            }
            
            // 4-Metric Cycling Computer Strip
            rideComputerStrip
        }
    }
    
    // MARK: - Turn-by-Turn Navigation Banner
    private func turnByTurnBanner(destination: NavDestination) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(vm.navManager.isReverseBreadcrumbActive ? CockpitTheme.neonAmber.opacity(0.2) : CockpitTheme.neonCyan.opacity(0.2))
                    .frame(width: 44, height: 44)
                
                Image(systemName: vm.navManager.isReverseBreadcrumbActive ? "arrow.uturn.backward" : "location.north.line.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(vm.navManager.isReverseBreadcrumbActive ? CockpitTheme.neonAmber : CockpitTheme.neonCyan)
            }
            
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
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
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.8))
                    .lineLimit(1)
            }
            
            Spacer(minLength: 4)
            
            if let remMiles = vm.navManager.remainingDistanceMiles {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(String(format: "%.1f mi", remMiles))
                        .font(.system(size: 13, weight: .heavy, design: .rounded))
                        .foregroundColor(.white)
                    if let eta = vm.navManager.estimatedTimeMinutes {
                        Text(String(format: "%.0f min", eta))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.white.opacity(0.65))
                    }
                }
            }
            
            Button(action: {
                vm.clearDestinationAndSync()
            }) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 22))
                    .foregroundColor(.white.opacity(0.6))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(glassCardBackground(cornerRadius: 18))
    }
    
    // MARK: - Speedometer Card
    private var speedometerCard: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(String(format: "%.1f", vm.locationManager.currentSpeedMph))
                        .font(.system(size: 32, weight: .black, design: .rounded))
                        .foregroundColor(.white)
                        .contentTransition(.numericText())
                    
                    Text("MPH")
                        .font(.system(size: 11, weight: .heavy, design: .rounded))
                        .foregroundColor(CockpitTheme.neonCyan)
                }
                
                HStack(spacing: 8) {
                    Label(vm.locationManager.cardinalHeading, systemImage: "safari.fill")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundColor(.white.opacity(0.75))
                    
                    Text(String(format: "%.0f ft", vm.locationManager.currentAltitudeFeet))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.55))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity)
        .background(glassCardBackground(cornerRadius: 20))
    }
    
    // MARK: - Partner Radar & Pairing Card
    private var partnerRadarCard: some View {
        Button(action: {
            vm.isPairingSheetPresented = true
        }) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(
                            vm.radioManager.isPaired
                            ? CockpitTheme.neonGreen.opacity(0.2)
                            : (vm.radioManager.discoveredRiders.isEmpty ? Color.white.opacity(0.1) : CockpitTheme.neonCyan.opacity(0.22))
                        )
                        .frame(width: 42, height: 42)
                    
                    if vm.radioManager.isPaired {
                        Image(systemName: "location.north.fill")
                            .font(.system(size: 19, weight: .bold))
                            .foregroundColor(CockpitTheme.neonGreen)
                            .rotationEffect(.degrees(vm.relativeArrowRotation))
                    } else {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(vm.radioManager.discoveredRiders.isEmpty ? CockpitTheme.neonCyan : CockpitTheme.neonGreen)
                    }
                }
                
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(vm.radioManager.isPaired ? CockpitTheme.neonGreen : (vm.radioManager.discoveredRiders.isEmpty ? CockpitTheme.neonCyan : CockpitTheme.neonGreen))
                            .frame(width: 7, height: 7)
                        
                        Text(vm.distanceStringToPartner)
                            .font(.system(size: 15, weight: .heavy, design: .rounded))
                            .foregroundColor(.white)
                            .lineLimit(1)
                    }
                    
                    Text(vm.partnerRelativePosition)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(vm.radioManager.isPaired ? CockpitTheme.neonGreen : .white.opacity(0.65))
                        .lineLimit(1)
                }
                
                Spacer(minLength: 0)
                
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.white.opacity(0.4))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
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
                label: "ENERGY",
                value: String(format: "%.0f", vm.metricsManager.activeCalories),
                unit: "KCAL"
            )
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 6)
        .background(glassCardBackground(cornerRadius: 16))
    }
    
    private var stripDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.12))
            .frame(width: 1, height: 24)
    }
    
    private func computerCell(label: String, value: String, unit: String, highlightColor: Color = .white) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.system(size: 9, weight: .heavy, design: .rounded))
                .foregroundColor(highlightColor == .white ? .white.opacity(0.55) : highlightColor)
            
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 14, weight: .heavy, design: .rounded))
                    .foregroundColor(highlightColor)
                    .contentTransition(.numericText())
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundColor(.white.opacity(0.55))
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
    
    // MARK: - Right-Side Floating Map Action Dock
    private var rightActionDock: some View {
        VStack(spacing: 10) {
            // Search Destination
            floatingDockButton(icon: "magnifyingglass", label: "Search", tint: CockpitTheme.neonCyan) {
                vm.isSearchSheetPresented = true
            }
            
            // Drop Pin on Map Mode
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
            
            // Home Base (Tap to Route Home / Save if unset; Long-Press to Reset)
            Button(action: {
                vm.navigateHome()
            }) {
                VStack(spacing: 2) {
                    Image(systemName: vm.navManager.homeBase != nil ? "house.fill" : "house.badge.plus")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(CockpitTheme.neonAmber)
                    Text("Home")
                        .font(.system(size: 8, weight: .bold, design: .rounded))
                        .foregroundColor(.white.opacity(0.75))
                }
                .frame(width: 44, height: 44)
            }
            .contextMenu {
                Button {
                    vm.setHomeBaseAsCurrentLocation()
                } label: {
                    Label("Save Current Location as Home Base", systemImage: "pin.fill")
                }
                if vm.navManager.homeBase != nil {
                    Button {
                        vm.navigateHome()
                    } label: {
                        Label("Navigate to Home Base", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                    }
                }
            }
            
            // Breadcrumb Retrace
            floatingDockButton(
                icon: "arrow.uturn.backward",
                label: "Retrace",
                tint: vm.navManager.isReverseBreadcrumbActive ? CockpitTheme.neonAmber : .white,
                isActive: vm.navManager.isReverseBreadcrumbActive
            ) {
                if vm.navManager.isReverseBreadcrumbActive {
                    vm.clearDestinationAndSync()
                } else {
                    vm.navManager.enableReverseBreadcrumbs()
                    vm.showToast("Breadcrumb Retrace Active")
                }
            }
            
            // Recenter Map Camera on GPS
            floatingDockButton(icon: "location.fill", label: "Center", tint: CockpitTheme.neonCyan) {
                vm.recenterOnUser()
            }
        }
        .padding(6)
        .background(glassCardBackground(cornerRadius: 24))
    }
    
    private func floatingDockButton(icon: String, label: String, tint: Color, isActive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(isActive ? .black : tint)
                Text(label)
                    .font(.system(size: 8, weight: .bold, design: .rounded))
                    .foregroundColor(isActive ? .black.opacity(0.8) : .white.opacity(0.75))
            }
            .frame(width: 44, height: 44)
            .background(
                Circle()
                    .fill(isActive ? tint : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }
    
    // MARK: - Bottom Control Deck
    private var bottomControlDeck: some View {
        VStack(spacing: 10) {
            // Quick Search & Home Base Pill Bar
            HStack(spacing: 10) {
                Button(action: {
                    vm.isSearchSheetPresented = true
                }) {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(CockpitTheme.neonCyan)
                        
                        Text(vm.navManager.currentDestination?.name ?? "Search destination, address, or trail...")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(vm.navManager.currentDestination != nil ? .white : .white.opacity(0.65))
                            .lineLimit(1)
                        
                        Spacer()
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
                        vm.setHomeBaseAsCurrentLocation()
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: "pin.fill")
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
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(glassCardBackground(cornerRadius: 18))
            
            // Main Action & Intercom Deck
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    // Start / Pause / Finish Ride Controls
                    if !vm.metricsManager.isRideActive {
                        Button(action: {
                            vm.startOrEndRide()
                        }) {
                            HStack(spacing: 6) {
                                Image(systemName: "play.fill")
                                Text("Start Ride")
                            }
                            .font(.system(size: 13, weight: .heavy, design: .rounded))
                            .foregroundColor(.black)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(CockpitTheme.neonGreen))
                        }
                    } else {
                        HStack(spacing: 6) {
                            Button(action: {
                                vm.metricsManager.togglePause()
                            }) {
                                Image(systemName: vm.metricsManager.isPaused ? "play.fill" : "pause.fill")
                                    .font(.system(size: 13, weight: .heavy))
                                    .foregroundColor(.black)
                                    .frame(width: 36, height: 34)
                                    .background(Circle().fill(CockpitTheme.neonAmber))
                            }
                            
                            Button(action: {
                                vm.startOrEndRide()
                            }) {
                                HStack(spacing: 5) {
                                    Image(systemName: "flag.checkered")
                                    Text("Finish")
                                }
                                .font(.system(size: 13, weight: .heavy, design: .rounded))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(Capsule().fill(CockpitTheme.neonCoral))
                            }
                        }
                    }
                    
                    Spacer(minLength: 4)
                    
                    // Audio Route & Pair Pill
                    Button(action: {
                        vm.isPairingSheetPresented = true
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: vm.audioManager.isHeadsetConnected ? "airpodspro" : "speaker.wave.2.fill")
                                .foregroundColor(vm.audioManager.isHeadsetConnected ? CockpitTheme.neonGreen : CockpitTheme.neonCyan)
                            Text(vm.audioManager.audioRouteDescription)
                                .lineLimit(1)
                        }
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white.opacity(0.9))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(Color.white.opacity(0.1)))
                    }
                    
                    // Hands-Free Open Mic Button
                    Button(action: {
                        vm.audioManager.toggleOpenMic()
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: vm.audioManager.isOpenMicEnabled ? "mic.fill" : "mic.slash.fill")
                            Text(vm.audioManager.isOpenMicEnabled ? "Open Mic" : "PTT Only")
                        }
                        .font(.system(size: 12, weight: .heavy, design: .rounded))
                        .foregroundColor(vm.audioManager.isOpenMicEnabled ? .black : .white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            Capsule()
                                .fill(vm.audioManager.isOpenMicEnabled ? CockpitTheme.neonGreen : Color.white.opacity(0.12))
                        )
                    }
                }
                
                // TACTICAL PUSH-TO-TALK (PTT) BAR WITH LIVE 12-BAND SPECTRUM VISUALIZER
                tacticalPushToTalkBar
            }
            .padding(12)
            .background(glassCardBackground(cornerRadius: 24))
        }
    }
    
    // MARK: - Tactical Push-to-Talk Control (Dedicated Gesture Surface)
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
            
            HStack(spacing: 14) {
                // Live 12-Bar Audio Spectrum Visualizer
                HStack(spacing: 3) {
                    ForEach(0..<vm.audioManager.audioBands.count, id: \.self) { idx in
                        let level = CGFloat(vm.audioManager.audioBands[idx])
                        Capsule()
                            .fill(isTransmitting ? Color.white : CockpitTheme.neonCyan)
                            .frame(width: 3.5, height: isTransmitting ? max(8, level * 36) : 10)
                            .animation(.easeOut(duration: 0.08), value: level)
                    }
                }
                .frame(height: 36)
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(pttHeadlineText)
                        .font(.system(size: 16, weight: .black, design: .rounded))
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
                    .font(.system(size: 26, weight: .bold))
                    .foregroundColor(vm.audioManager.isOpenMicEnabled && !vm.audioManager.isPushToTalkPressed ? .black : .white)
                    .scaleEffect(isTransmitting ? 1.12 : 1.0)
                    .animation(.spring(response: 0.25, dampingFraction: 0.6), value: isTransmitting)
            }
            .padding(.horizontal, 16)
        }
        .frame(height: 60)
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
            return "HANDS-FREE INTERCOM ACTIVE"
        } else {
            return "HOLD TO TALK"
        }
    }
    
    private var pttSubtitleText: String {
        if vm.audioManager.isPushToTalkPressed {
            return vm.radioManager.isPaired ? "Release thumb when finished speaking" : "Testing mic levels • Tap Pair to connect rider"
        } else if vm.audioManager.isOpenMicEnabled {
            return vm.radioManager.isPaired ? "Continuous duplex voice link open" : "Local mic monitor active • Tap Pair to connect"
        } else {
            return vm.radioManager.isPaired ? "Connected to \(vm.radioManager.connectedPartnerName ?? "Partner")" : "Works solo (mic test) or paired with partner"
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

// MARK: - Destination Search Sheet (Direct Enter Search + Live Autocomplete)
struct DestinationSearchSheet: View {
    @ObservedObject var vm: BikeSyncViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var query: String = ""
    @FocusState private var isInputFocused: Bool
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Custom Search Bar with Explicit Search Button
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
                    // Quick Actions Section
                    Section("Quick Actions") {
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
                        
                        if let home = vm.navManager.homeBase {
                            Button(action: {
                                vm.navigateHome()
                                dismiss()
                            }) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Label("Navigate to Home Base", systemImage: "house.fill")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundColor(CockpitTheme.neonAmber)
                                    Text(home.subtitle)
                                        .font(.system(size: 12))
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        
                        Button(action: {
                            vm.setHomeBaseAsCurrentLocation()
                            dismiss()
                        }) {
                            Label("Set Current GPS Location as Home Base", systemImage: "pin.fill")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundColor(.primary)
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
                            Button(action: {
                                vm.navManager.selectSuggestion(item, from: vm.locationManager.effectiveCoordinate) { dest in
                                    vm.frameDestination(dest)
                                    vm.radioManager.broadcastDestination(dest)
                                    vm.showToast("Routing to \(dest.name)")
                                }
                                dismiss()
                            }) {
                                HStack(spacing: 12) {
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
            vm.frameDestination(dest)
            vm.radioManager.broadcastDestination(dest)
            vm.showToast("Routing to \(dest.name)")
            dismiss()
        }
    }
}

// MARK: - Partner Pairing & Audio Selection Sheet
struct PairingAndAudioSheet: View {
    @ObservedObject var vm: BikeSyncViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var editedName: String = ""
    
    var body: some View {
        NavigationStack {
            List {
                // 1. Current Connection Status
                Section("Current Pairing Status") {
                    HStack(spacing: 12) {
                        Circle()
                            .fill(vm.radioManager.isPaired ? CockpitTheme.neonGreen : Color.orange)
                            .frame(width: 12, height: 12)
                        
                        VStack(alignment: .leading, spacing: 2) {
                            Text(vm.radioManager.isPaired ? "Paired with \(vm.radioManager.connectedPartnerName ?? "Partner")" : "Riding Solo (Not Paired)")
                                .font(.system(size: 16, weight: .bold))
                            Text(vm.radioManager.isPaired ? "Live voice intercom, radar & route sync active" : "All map, navigation, and ride metrics work solo")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                        }
                        
                        Spacer()
                        
                        if vm.radioManager.isPaired {
                            Button("Unpair") {
                                vm.radioManager.disconnectPartner()
                            }
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(CockpitTheme.neonCoral)
                        }
                    }
                }
                
                // 2. Incoming Invitation Alert (if manual accept is used)
                if let invite = vm.radioManager.pendingInvitation {
                    Section("Incoming Pairing Request") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("\(invite.peerID.displayName) wants to pair with you")
                                .font(.system(size: 15, weight: .bold))
                            HStack(spacing: 12) {
                                Button("Accept & Pair") {
                                    vm.radioManager.respondToInvitation(accept: true)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.green)
                                
                                Button("Decline") {
                                    vm.radioManager.respondToInvitation(accept: false)
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                
                // 3. Select Nearby Cyclist to Pair With
                Section {
                    if vm.radioManager.discoveredRiders.isEmpty {
                        HStack(spacing: 12) {
                            ProgressView()
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Scanning for nearby cyclists...")
                                    .font(.system(size: 14, weight: .medium))
                                Text("Open BikeSync on your partner's iPhone within 100 ft")
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    } else {
                        ForEach(vm.radioManager.discoveredRiders) { rider in
                            HStack {
                                Image(systemName: "bicycle.circle.fill")
                                    .font(.system(size: 26))
                                    .foregroundColor(CockpitTheme.neonCyan)
                                
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rider.riderName)
                                        .font(.system(size: 16, weight: .bold))
                                    Text("Nearby via Peer-to-Peer Radio")
                                        .font(.system(size: 12))
                                        .foregroundColor(.secondary)
                                }
                                
                                Spacer()
                                
                                Button(action: {
                                    vm.radioManager.connectToRider(rider)
                                    dismiss()
                                }) {
                                    Text(vm.radioManager.connectedPeer == rider.peerID ? "Connected" : "Pair")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundColor(.black)
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 7)
                                        .background(Capsule().fill(CockpitTheme.neonGreen))
                                }
                            }
                        }
                    }
                    
                    Button(action: {
                        vm.radioManager.rescanForRiders()
                    }) {
                        Label("Refresh Radar Scan", systemImage: "arrow.clockwise")
                            .font(.system(size: 14, weight: .semibold))
                    }
                } header: {
                    Text("Select Rider to Pair With")
                }
                
                // 4. Solo Testing / Virtual Partner Demo
                Section {
                    if !vm.radioManager.isVirtualPartnerActive {
                        Button(action: {
                            vm.radioManager.startVirtualPartner(around: vm.locationManager.effectiveCoordinate)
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
                            vm.radioManager.stopVirtualPartner()
                        }
                        .foregroundColor(CockpitTheme.neonCoral)
                    }
                    
                    Toggle("Mic Loopback Test (Hear Yourself in Headset)", isOn: $vm.audioManager.isLoopbackTestEnabled)
                        .font(.system(size: 14, weight: .medium))
                } header: {
                    Text("Solo Verification & Audio Check")
                }
                
                // 5. Your Rider Identity
                Section("Your Bike Display Name") {
                    HStack {
                        TextField("Your Name (e.g. Jordan)", text: $editedName)
                            .submitLabel(.done)
                            .onSubmit {
                                vm.radioManager.updateRiderName(editedName)
                            }
                        
                        if editedName != vm.radioManager.myRiderName && !editedName.isEmpty {
                            Button("Save") {
                                vm.radioManager.updateRiderName(editedName)
                            }
                            .font(.system(size: 13, weight: .bold))
                        }
                    }
                    
                    Toggle("Auto-Accept Partner Requests", isOn: $vm.radioManager.autoAcceptInvitations)
                        .font(.system(size: 14))
                }
            }
            .navigationTitle("Partner Pairing & Intercom")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if !editedName.isEmpty && editedName != vm.radioManager.myRiderName {
                            vm.radioManager.updateRiderName(editedName)
                        }
                        dismiss()
                    }
                }
            }
            .onAppear {
                editedName = vm.radioManager.myRiderName
            }
        }
    }
}

// MARK: - Completed Ride Summary Sheet
struct RideSummarySheet: View {
    let summary: CompletedRideSummary
    let onDismiss: () -> Void
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                VStack(spacing: 6) {
                    Image(systemName: "flag.checkered.circle.fill")
                        .font(.system(size: 48))
                        .foregroundColor(CockpitTheme.neonGreen)
                    Text("Ride Completed")
                        .font(.system(size: 24, weight: .black, design: .rounded))
                    Text(summary.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                }
                .padding(.top, 12)
                
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                    summaryCard(title: "DISTANCE", value: String(format: "%.2f mi", summary.distanceMiles))
                    summaryCard(title: "MOVING TIME", value: summary.movingTimeFormatted)
                    summaryCard(title: "AVG SPEED", value: String(format: "%.1f mph", summary.averageSpeedMph))
                    summaryCard(title: "MAX SPEED", value: String(format: "%.1f mph", summary.maxSpeedMph))
                    summaryCard(title: "ELEVATION GAIN", value: String(format: "%.0f ft", summary.elevationGainFeet))
                    summaryCard(title: "ACTIVE ENERGY", value: String(format: "%.0f kcal", summary.caloriesBurned))
                }
                .padding(.horizontal, 16)
                
                Spacer()
                
                Button(action: onDismiss) {
                    Text("Done")
                        .font(.system(size: 17, weight: .black, design: .rounded))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(RoundedRectangle(cornerRadius: 16).fill(CockpitTheme.neonGreen))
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
                .font(.system(size: 20, weight: .black, design: .rounded))
                .foregroundColor(.primary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(UIColor.secondarySystemBackground)))
    }
}
