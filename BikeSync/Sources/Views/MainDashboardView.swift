import SwiftUI
import MapKit

public struct MainDashboardView: View {
    @StateObject private var vm = BikeSyncViewModel()
    @State private var mapPosition: MapCameraPosition = .userLocation(fallback: .automatic)
    
    public init() {}
    
    public var body: some View {
        ZStack {
            // 1. FULLSCREEN MAP WITH USER, PARTNER, DESTINATION & ROUTE
            Map(position: $mapPosition) {
                UserAnnotation()
                
                // Active Partner
                if let partner = vm.radioManager.partnerTelemetry {
                    Annotation("Partner", coordinate: partner.coordinate) {
                        PartnerMarker(isTalking: partner.isTalking, battery: partner.batteryLevel, isSignalLost: false)
                    }
                } else if let lastCoord = vm.radioManager.lastKnownPartnerCoordinate {
                    // Last Known Position when signal dropped
                    Annotation("Last Seen", coordinate: lastCoord) {
                        PartnerMarker(isTalking: false, battery: 0, isSignalLost: true)
                    }
                }
                
                // Destination Pin
                if let dest = vm.navManager.currentDestination {
                    Marker(dest.name, coordinate: dest.coordinate)
                        .tint(.red)
                }
                
                // Home Base Pin
                if let home = vm.navManager.homeBase {
                    Annotation("Home Base", coordinate: home.coordinate) {
                        Image(systemName: "house.circle.fill")
                            .font(.system(size: 26))
                            .foregroundColor(.yellow)
                    }
                }
                
                // Active Route or Reverse Breadcrumb Polyline
                if let polyline = vm.navManager.routePolyline {
                    MapPolyline(polyline)
                        .stroke(vm.navManager.isReverseBreadcrumbActive ? Color.yellow : Color.blue, lineWidth: 6)
                }
            }
            .mapStyle(.standard(elevation: .realistic))
            .mapControls {
                MapUserLocationButton()
                MapCompass()
                MapScaleView()
            }
            .ignoresSafeArea()
            
            // 2. HEADS-UP CYCLING OVERLAY
            VStack(spacing: 10) {
                // TOP HUD: Connection & Ride Metrics Bar
                topMetricsHUDBar
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                
                // NAVIGATION / DESTINATION BAR
                navigationQuickBar
                    .padding(.horizontal, 16)
                
                Spacer()
                
                // BOTTOM VOICE & WALKIE-TALKIE BAR
                bottomVoiceBar
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
            }
        }
        .sheet(isPresented: $vm.isSearchSheetPresented) {
            DestinationSearchSheet(vm: vm)
        }
    }
    
    // MARK: - Top HUD: Ride Computer & Partner Radar
    private var topMetricsHUDBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                // Radar Directional Arrow pointing to partner
                ZStack {
                    Circle()
                        .fill(Color(UIColor.systemBackground).opacity(0.9))
                        .frame(width: 44, height: 44)
                        .shadow(radius: 3)
                    
                    Image(systemName: "arrow.up")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundColor(vm.radioManager.connectionState == .connected ? .green : .orange)
                        .rotationEffect(.degrees(vm.relativeArrowRotation))
                }
                
                // Partner Distance & Relative Position
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(vm.radioManager.connectionState == .connected ? Color.green : Color.orange)
                            .frame(width: 8, height: 8)
                        
                        Text(vm.distanceStringToPartner)
                            .font(.system(size: 17, weight: .heavy))
                            .foregroundColor(.primary)
                    }
                    
                    Text(vm.partnerRelativePosition)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.secondary)
                }
                
                Spacer()
                
                // Speed & Auto-Pause Indicator
                VStack(alignment: .trailing, spacing: 1) {
                    HStack(alignment: .lastTextBaseline, spacing: 2) {
                        Text(String(format: "%.1f", vm.locationManager.currentSpeedMph))
                            .font(.system(size: 24, weight: .bold, design: .rounded))
                            .foregroundColor(.blue)
                        Text("MPH")
                            .font(.system(size: 10, weight: .heavy))
                            .foregroundColor(.secondary)
                    }
                    
                    if vm.metricsManager.isAutoPaused {
                        Text("AUTO-PAUSED")
                            .font(.system(size: 9, weight: .heavy))
                            .foregroundColor(.orange)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color(UIColor.systemBackground).opacity(0.9))
                .cornerRadius(10)
            }
            
            // Trip Metrics Bar (Distance, Moving Time, Calories)
            if vm.metricsManager.isRideActive {
                Divider()
                HStack(spacing: 16) {
                    metricItem(title: "DISTANCE", value: String(format: "%.2f mi", vm.metricsManager.totalDistanceMiles))
                    metricItem(title: "TIME", value: vm.metricsManager.formattedMovingTime)
                    metricItem(title: "AVG SPEED", value: String(format: "%.1f mph", vm.metricsManager.averageSpeedMph))
                    metricItem(title: "CALORIES", value: String(format: "%.0f kcal", vm.metricsManager.activeCalories))
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(.ultraThinMaterial)
                .shadow(radius: 6)
        )
    }
    
    private func metricItem(title: String, value: String) -> some View {
        VStack(spacing: 1) {
            Text(title)
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(.secondary)
            Text(value)
                .font(.system(size: 13, weight: .heavy, design: .rounded))
                .foregroundColor(.primary)
        }
        .frame(maxWidth: .infinity)
    }
    
    // MARK: - Navigation Quick Bar
    private var navigationQuickBar: some View {
        HStack(spacing: 8) {
            // Home Base Button
            Button(action: {
                vm.navigateHome()
            }) {
                HStack(spacing: 5) {
                    Image(systemName: "house.fill")
                    Text("Home")
                        .font(.system(size: 13, weight: .bold))
                }
                .foregroundColor(.yellow)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color(UIColor.systemBackground).opacity(0.85))
                .cornerRadius(12)
            }
            .contextMenu {
                Button("Set Current Location as Home Base") {
                    vm.setHomeBaseAsCurrentLocation()
                }
            }
            
            // Search / Pick Destination Button
            Button(action: {
                vm.isSearchSheetPresented = true
            }) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                    Text(vm.navManager.currentDestination?.name ?? "Set Destination...")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundColor(.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(UIColor.systemBackground).opacity(0.85))
                .cornerRadius(12)
            }
            
            // Retrace Steps (Breadcrumbs) Button (For Dead Zones)
            Button(action: {
                vm.navManager.enableReverseBreadcrumbs()
            }) {
                Image(systemName: "arrow.uturn.backward.circle.fill")
                    .font(.system(size: 20))
                    .foregroundColor(vm.navManager.isReverseBreadcrumbActive ? .yellow : .secondary)
                    .padding(6)
                    .background(Color(UIColor.systemBackground).opacity(0.85))
                    .clipShape(Circle())
            }
            
            // Clear Route
            if vm.navManager.currentDestination != nil || vm.navManager.isReverseBreadcrumbActive {
                Button(action: {
                    vm.clearDestinationAndSync()
                }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundColor(.secondary)
                        .padding(6)
                        .background(Color(UIColor.systemBackground).opacity(0.85))
                        .clipShape(Circle())
                }
            }
        }
    }
    
    // MARK: - Bottom Voice & Ride Control Bar
    private var bottomVoiceBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                // Start / Stop Ride Button (Apple Health Workout)
                Button(action: {
                    vm.toggleRide()
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: vm.metricsManager.isRideActive ? "stop.fill" : "play.fill")
                        Text(vm.metricsManager.isRideActive ? "End Ride" : "Start Ride")
                            .font(.system(size: 13, weight: .heavy))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(vm.metricsManager.isRideActive ? Color.red : Color.green)
                    .cornerRadius(14)
                    .shadow(radius: 2)
                }
                
                Spacer()
                
                // Headset Indicator Badge
                HStack(spacing: 4) {
                    Image(systemName: vm.audioManager.isHeadsetConnected ? "headphones" : "speaker.wave.2")
                        .foregroundColor(vm.audioManager.isHeadsetConnected ? .green : .secondary)
                    Text(vm.audioManager.isHeadsetConnected ? "Headset" : "Speaker")
                        .font(.system(size: 11, weight: .semibold))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color(UIColor.systemBackground).opacity(0.85))
                .cornerRadius(10)
                
                // Hands-Free Open Mic Toggle
                Button(action: {
                    vm.audioManager.isOpenMicEnabled.toggle()
                }) {
                    HStack(spacing: 5) {
                        Image(systemName: vm.audioManager.isOpenMicEnabled ? "mic.fill" : "mic.slash")
                        Text(vm.audioManager.isOpenMicEnabled ? "Open Mic" : "Muted")
                            .font(.system(size: 12, weight: .bold))
                    }
                    .foregroundColor(vm.audioManager.isOpenMicEnabled ? .white : .primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(vm.audioManager.isOpenMicEnabled ? Color.green : Color(UIColor.systemBackground).opacity(0.85))
                    .cornerRadius(12)
                }
            }
            
            // Giant Walkie-Talkie Push-to-Talk (PTT) Button
            Button(action: {}) {
                HStack(spacing: 10) {
                    Image(systemName: "waveform")
                        .font(.system(size: 24, weight: .bold))
                    
                    Text(vm.audioManager.isPushToTalkPressed ? "TRANSMITTING..." : (vm.audioManager.isOpenMicEnabled ? "HANDS-FREE ACTIVE" : "HOLD TO TALK"))
                        .font(.system(size: 17, weight: .heavy))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 58)
                .background(
                    vm.audioManager.isPushToTalkPressed ? Color.red : (vm.audioManager.isOpenMicEnabled ? Color.green : Color.blue)
                )
                .foregroundColor(.white)
                .cornerRadius(18)
                .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !vm.audioManager.isPushToTalkPressed {
                            vm.audioManager.isPushToTalkPressed = true
                        }
                    }
                    .onEnded { _ in
                        vm.audioManager.isPushToTalkPressed = false
                    }
            )
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(.ultraThinMaterial)
                .shadow(radius: 8)
        )
    }
}

// MARK: - Destination Search Sheet
struct DestinationSearchSheet: View {
    @ObservedObject var vm: BikeSyncViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    
    var body: some View {
        NavigationStack {
            List {
                Section(header: Text("Quick Destinations")) {
                    Button(action: {
                        vm.navigateHome()
                        dismiss()
                    }) {
                        Label("Home Base", systemImage: "house.fill")
                            .foregroundColor(.yellow)
                    }
                    
                    Button(action: {
                        vm.setHomeBaseAsCurrentLocation()
                    }) {
                        Label("Save Current Location as Home Base", systemImage: "pin.fill")
                            .foregroundColor(.blue)
                    }
                }
                
                Section(header: Text("Search Results")) {
                    ForEach(vm.navManager.searchResults, id: \.self) { result in
                        Button(action: {
                            if let loc = vm.locationManager.userLocation?.coordinate {
                                vm.navManager.selectSearchResult(result, from: loc)
                                if let dest = vm.navManager.currentDestination {
                                    vm.radioManager.broadcastDestination(dest)
                                }
                            }
                            dismiss()
                        }) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(result.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(.primary)
                                Text(result.subtitle)
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Find Destination")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "Search address, park, or trail...")
            .onChange(of: searchText) { newQuery in
                vm.navManager.updateSearchQuery(newQuery)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Partner Map Marker View
struct PartnerMarker: View {
    let isTalking: Bool
    let battery: Float
    let isSignalLost: Bool
    
    var body: some View {
        VStack(spacing: 2) {
            ZStack {
                Circle()
                    .fill(isSignalLost ? Color.orange.opacity(0.3) : (isTalking ? Color.green.opacity(0.3) : Color.blue.opacity(0.2)))
                    .frame(width: isTalking ? 50 : 38, height: isTalking ? 50 : 38)
                    .animation(isTalking ? .easeInOut(duration: 0.4).repeatForever() : .default, value: isTalking)
                
                Circle()
                    .fill(isSignalLost ? Color.orange : (isTalking ? Color.green : Color.blue))
                    .frame(width: 30, height: 30)
                
                Image(systemName: isSignalLost ? "exclamationmark.circle.fill" : "figure.outdoor.cycle")
                    .foregroundColor(.white)
                    .font(.system(size: 14, weight: .bold))
            }
            
            Text(isSignalLost ? "Last Seen" : "Partner")
                .font(.system(size: 10, weight: .bold))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.ultraThinMaterial)
                .cornerRadius(6)
        }
    }
}
