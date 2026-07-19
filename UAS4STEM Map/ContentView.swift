//
//  ContentView.swift
//  UAS4STEM Map
//
//  Created by Daniel Skendaj on 7/8/25.
//
//  Combined ground-station app:
//   - Plan mode:    tap the map to drop "planned" (guess) pins, synced to the
//                   laptop server.
//   - Confirm mode: when the drone is directly over a target, tap its button
//                   and the server records the drone's live MAVLink position.
//

import SwiftUI
import MapKit

enum CaptureMode: String, CaseIterable, Identifiable {
    case plan
    case confirm
    var id: String { rawValue }
}

struct ContentView: View {
    @StateObject private var client = ServerClient()
    @AppStorage("laptopHost") private var laptopHost: String = ""
    @AppStorage("laptopPort") private var laptopPort: String = "8765"
    @AppStorage("mapCenterLat") private var mapCenterLat: Double = FieldConfig.latitude
    @AppStorage("mapCenterLon") private var mapCenterLon: Double = FieldConfig.longitude

    @State private var mode: CaptureMode = .plan
    @State private var selectedPlanned: TargetOption = .tower
    @State private var camera: MapCameraPosition = .region(FieldConfig.region)
    @State private var showSettings = false
    @State private var showList = true

    var body: some View {
        mapLayer
            .ignoresSafeArea()
            .overlay(alignment: .top) { statusBar.padding(.top, 8) }
            .overlay(alignment: .leading) { listColumn.padding(.leading, 12) }
            .overlay(alignment: .trailing) { controlPanel.padding(.trailing, 12) }
            .overlay(alignment: .bottomLeading) { recenterButton.padding(20) }
            .sheet(isPresented: $showSettings) {
                SettingsView(
                    host: $laptopHost,
                    port: $laptopPort,
                    client: client,
                    mapCenterLat: mapCenterLat,
                    mapCenterLon: mapCenterLon,
                    onApplyCenter: { setMapCenter($0) }
                )
            }
            .onAppear {
                client.start()
                camera = .region(configuredRegion)
            }
    }

    // MARK: - Map center

    private var configuredCenter: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: mapCenterLat, longitude: mapCenterLon)
    }

    private var configuredRegion: MKCoordinateRegion {
        MKCoordinateRegion(
            center: configuredCenter,
            span: MKCoordinateSpan(latitudeDelta: FieldConfig.zoomSpan,
                                   longitudeDelta: FieldConfig.zoomSpan)
        )
    }

    /// Sets where the map is centered (and where the re-center button returns
    /// to), then moves there once. Used by both the lat/lon fields and the
    /// "center on drone" button in Settings. The map never follows the drone
    /// continuously — this is a one-shot snapshot.
    private func setMapCenter(_ coordinate: CLLocationCoordinate2D) {
        mapCenterLat = coordinate.latitude
        mapCenterLon = coordinate.longitude
        withAnimation(.easeInOut) { camera = .region(configuredRegion) }
    }

    // MARK: - Map

    private var mapLayer: some View {
        MapReader { proxy in
            Map(position: $camera, interactionModes: [.pan, .zoom, .rotate]) {
                ForEach(client.waypoints) { wp in
                    if let coordinate = wp.coordinate {
                        Annotation(wp.target, coordinate: coordinate) {
                            WaypointMapPin(waypoint: wp)
                        }
                    }
                }
                if let drone = client.drone, drone.isLive, let coordinate = drone.coordinate {
                    Annotation("Drone", coordinate: coordinate) {
                        DroneMapPin(heading: drone.heading)
                    }
                }
            }
            .mapStyle(.imagery(elevation: .flat))
            .onTapGesture(coordinateSpace: .local) { position in
                guard let coordinate = proxy.convert(position, from: .local) else { return }
                if mode == .plan {
                    client.addPlanned(selectedPlanned, at: coordinate)
                } else {
                    client.actionStatus = .info("Confirm mode records at the drone — switch to Estimate to tap pins onto the map")
                }
            }
        }
    }

    // MARK: - Top status bar

    private var statusBar: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                Circle()
                    .fill(client.serverReachable ? .green : .red)
                    .frame(width: 9, height: 9)
                Text(serverStatusText)
            }
            Divider().frame(height: 14)
            HStack(spacing: 6) {
                Image(systemName: "airplane")
                    .font(.system(size: 11))
                Text(droneStatusText)
            }
        }
        .font(.system(size: 13, weight: .medium, design: .rounded))
        .foregroundStyle(.primary)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.thinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.black.opacity(0.15)))
    }

    private var serverStatusText: String {
        if !client.isConfigured { return "Server not set" }
        return client.serverReachable ? "Server \(laptopHost)" : "Server unreachable"
    }

    private var droneStatusText: String {
        guard let drone = client.drone else { return "Drone: no link" }
        if drone.isLive, drone.lat != nil { return "Drone: live" }
        if drone.connected, let age = drone.age { return "Drone: stale (\(Int(age))s)" }
        return "Drone: waiting for MAVLink"
    }

    // MARK: - Left column (waypoint list)

    private var listColumn: some View {
        HStack(alignment: .top, spacing: 8) {
            if showList {
                WaypointListPanel(client: client) { waypoint in
                    centerMap(on: waypoint)
                }
                .frame(width: 340)
                .frame(maxHeight: 620)
            }
            Button {
                withAnimation(.snappy) { showList.toggle() }
            } label: {
                Image(systemName: showList ? "sidebar.left" : "list.bullet")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 40, height: 40)
                    .background(.thinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(.black.opacity(0.15)))
            }
        }
    }

    private func centerMap(on waypoint: Waypoint) {
        guard let coordinate = waypoint.coordinate else { return }
        withAnimation(.easeInOut) {
            camera = .region(MKCoordinateRegion(
                center: coordinate,
                span: MKCoordinateSpan(latitudeDelta: FieldConfig.zoomSpan / 2,
                                       longitudeDelta: FieldConfig.zoomSpan / 2)
            ))
        }
    }

    // MARK: - Right control panel

    private var controlPanel: some View {
        VStack(spacing: 14) {
            HStack {
                Text("Targets")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                Spacer()
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.secondary)
                }
            }

            Picker("Mode", selection: $mode) {
                Text("Estimate").tag(CaptureMode.plan)
                Text("Confirm").tag(CaptureMode.confirm)
            }
            .pickerStyle(.segmented)

            if mode == .plan {
                planPanel
            } else {
                confirmPanel
            }

            statusLine
        }
        .padding(16)
        .frame(width: 300)
        .background(.thinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .overlay(
            RoundedRectangle(cornerRadius: 22)
                .strokeBorder(
                    mode == .plan ? Color.orange.opacity(0.8) : Color.green.opacity(0.8),
                    style: StrokeStyle(lineWidth: 2.5, dash: mode == .plan ? [7, 5] : [])
                )
        )
    }

    private var planPanel: some View {
        VStack(spacing: 10) {
            Label("Pick a target, then tap the map to drop an estimated pin.",
                  systemImage: "hand.tap.fill")
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            ForEach(TargetOption.plannedChoices) { option in
                Button {
                    selectedPlanned = option
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: option.icon)
                            .frame(width: 26)
                        Text(option.title)
                        Spacer()
                        if selectedPlanned == option {
                            Image(systemName: "checkmark")
                                .font(.system(size: 14, weight: .bold))
                        }
                    }
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(selectedPlanned == option ? .white : .primary)
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(
                        RoundedRectangle(cornerRadius: 13)
                            .fill(selectedPlanned == option ? AnyShapeStyle(option.color.gradient) : AnyShapeStyle(.clear))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 13)
                            .strokeBorder(option.color.opacity(selectedPlanned == option ? 0 : 0.6),
                                          style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var confirmPanel: some View {
        VStack(spacing: 10) {
            Label("Drone directly over a target? Tap it to record the drone's live position.",
                  systemImage: "scope")
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            ForEach(TargetOption.confirmedChoices) { option in
                ConfirmButton(
                    option: option,
                    busy: client.busyTarget == option.title,
                    disabled: client.busyTarget != nil
                ) {
                    client.confirmOverhead(option)
                }
            }
        }
    }

    private var statusLine: some View {
        Group {
            switch client.actionStatus {
            case .idle:
                Text(client.isConfigured ? " " : "Tap the gear to set the laptop's IP address")
                    .foregroundStyle(.secondary)
            case .info(let message):
                Text(message).foregroundStyle(.secondary)
            case .success(let message):
                Text("✓ \(message)").foregroundStyle(.green)
            case .warning(let message):
                Text(message).foregroundStyle(.orange)
            case .failure(let message):
                Text(message).foregroundStyle(.red)
            }
        }
        .font(.system(size: 13, weight: .medium, design: .rounded))
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
    }

    private var recenterButton: some View {
        Button {
            withAnimation(.easeInOut) { camera = .region(configuredRegion) }
        } label: {
            Image(systemName: "scope")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .background(.thinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(.black.opacity(0.15)))
        }
    }
}

// MARK: - Map pins

/// Planned pins: dashed outline + "?" badge. Confirmed pins: solid + check badge.
struct WaypointMapPin: View {
    let waypoint: Waypoint

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if waypoint.kind == .planned {
                Circle()
                    .fill(.white.opacity(0.88))
                    .strokeBorder(waypoint.color, style: StrokeStyle(lineWidth: 2.5, dash: [4, 3]))
                    .frame(width: 38, height: 38)
                Image(systemName: waypoint.icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(waypoint.color)
                    .frame(width: 38, height: 38)
                badge(text: "?", color: .orange)
            } else {
                Circle()
                    .fill(waypoint.color.gradient)
                    .strokeBorder(.white, lineWidth: 2)
                    .frame(width: 38, height: 38)
                Image(systemName: waypoint.icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                badge(text: "✓", color: .green)
            }
        }
        .opacity(waypoint.isPending ? 0.65 : 1)
        .shadow(radius: 3)
    }

    private func badge(text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .heavy))
            .foregroundStyle(.white)
            .frame(width: 16, height: 16)
            .background(color, in: Circle())
            .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
            .offset(x: 5, y: -5)
    }
}

struct DroneMapPin: View {
    let heading: Double?

    var body: some View {
        ZStack {
            Circle()
                .fill(.black.opacity(0.65))
                .strokeBorder(.white, lineWidth: 2)
                .frame(width: 34, height: 34)
            Image(systemName: "location.north.fill")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .rotationEffect(.degrees(heading ?? 0))
        }
        .shadow(radius: 3)
    }
}

// MARK: - Confirm button (UAS Remote style)

struct ConfirmButton: View {
    let option: TargetOption
    let busy: Bool
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                HStack(spacing: 10) {
                    Image(systemName: option.icon)
                    Text(option.title)
                }
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .opacity(busy ? 0 : 1)
                if busy {
                    ProgressView().tint(.white)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(option.color.gradient)
            )
            .shadow(color: option.color.opacity(0.35), radius: 7, x: 0, y: 4)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled && !busy ? 0.55 : 1)
    }
}

// MARK: - Waypoint list

struct WaypointListPanel: View {
    @ObservedObject var client: ServerClient
    let onSelect: (Waypoint) -> Void
    @State private var pendingDelete: Waypoint?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Waypoints")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                Spacer()
                Text("\(client.waypoints.count)")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            if client.waypoints.isEmpty {
                Text("No waypoints yet.\nEstimate pins by tapping the map, or confirm targets when the drone is overhead.")
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(24)
                Spacer(minLength: 0)
            } else {
                List {
                    ForEach(client.waypoints) { wp in
                        WaypointRow(waypoint: wp) {
                            onSelect(wp)
                        } onDelete: {
                            pendingDelete = wp
                        }
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                pendingDelete = wp
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(.thinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.black.opacity(0.15)))
        .confirmationDialog(
            "Delete waypoint?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { wp in
            Button("Delete \(wp.target)", role: .destructive) {
                client.delete(wp)
            }
            Button("Cancel", role: .cancel) {}
        } message: { wp in
            let kind = wp.kind == .planned ? "estimated" : "confirmed"
            Text("Removes this \(kind) \(wp.target) from the iPad and the server. This can't be undone.")
        }
    }
}

struct WaypointRow: View {
    let waypoint: Waypoint
    let onTap: () -> Void
    let onDelete: () -> Void
    @State private var copied = false

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                if waypoint.kind == .planned {
                    Circle()
                        .fill(.white.opacity(0.7))
                        .strokeBorder(waypoint.color, style: StrokeStyle(lineWidth: 2, dash: [3.5, 2.5]))
                    Image(systemName: waypoint.icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(waypoint.color)
                } else {
                    Circle().fill(waypoint.color.gradient)
                    Image(systemName: waypoint.icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(waypoint.target)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                    kindBadge
                    if waypoint.isPending {
                        Image(systemName: "icloud.slash")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                    }
                }
                Text("\(waypoint.coordinateText)  ·  \(waypoint.displayTime)")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if waypoint.coordinate != nil {
                Button {
                    UIPasteboard.general.string = String(
                        format: "%.7f,%.7f", waypoint.lat ?? 0, waypoint.lon ?? 0
                    )
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.2))
                        copied = false
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 14))
                        .foregroundStyle(copied ? .green : .secondary)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.borderless)
            }

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
                    .font(.system(size: 14))
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.borderless)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }

    private var kindBadge: some View {
        Text(waypoint.kind == .planned ? "ESTIMATED" : "CONFIRMED")
            .font(.system(size: 9, weight: .heavy))
            .foregroundStyle(waypoint.kind == .planned ? Color.orange : Color.green)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .overlay(
                Capsule().strokeBorder(
                    waypoint.kind == .planned ? Color.orange : Color.green,
                    style: StrokeStyle(lineWidth: 1, dash: waypoint.kind == .planned ? [3, 2] : [])
                )
            )
    }
}

// MARK: - Settings (from UAS Remote)

struct SettingsView: View {
    @Binding var host: String
    @Binding var port: String
    @ObservedObject var client: ServerClient
    let mapCenterLat: Double
    let mapCenterLon: Double
    let onApplyCenter: (CLLocationCoordinate2D) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var latText: String = ""
    @State private var lonText: String = ""
    @State private var mapStatus: MapCenterStatus = .none

    enum MapCenterStatus: Equatable {
        case none
        case success(String)
        case failure(String)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Laptop server") {
                    TextField("IP address (e.g. 192.168.1.42)", text: $host)
                        .keyboardType(.decimalPad)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField("Port", text: $port)
                        .keyboardType(.numberPad)
                }
                Section {
                    Text("Both devices must be on the same Wi‑Fi network. The laptop's IP is shown by the server when you start it.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Map location") {
                    TextField("Latitude (−90 to 90)", text: $latText)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                    TextField("Longitude (−180 to 180)", text: $lonText)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()

                    Button {
                        applyTypedCenter()
                    } label: {
                        Label("Set map center", systemImage: "mappin.and.ellipse")
                    }

                    Button {
                        centerOnDrone()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label("Center on drone", systemImage: "location.fill")
                            Text(droneSubtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(client.drone?.coordinate == nil)

                    if case .success(let message) = mapStatus {
                        Text(message).font(.footnote).foregroundStyle(.green)
                    } else if case .failure(let message) = mapStatus {
                        Text(message).font(.footnote).foregroundStyle(.red)
                    }

                    Text("Sets where the map opens and where the re-center button returns to. “Center on drone” uses the drone's position at the moment you tap — the map does not follow the drone. Zoom level is set in AppConfig.swift.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                latText = String(format: "%.7f", mapCenterLat)
                lonText = String(format: "%.7f", mapCenterLon)
            }
        }
    }

    private var droneSubtitle: String {
        if let coordinate = client.drone?.coordinate {
            return String(format: "Drone at %.6f, %.6f", coordinate.latitude, coordinate.longitude)
        }
        return "Drone location unavailable"
    }

    private func applyTypedCenter() {
        guard let lat = Double(latText.trimmingCharacters(in: .whitespaces)),
              let lon = Double(lonText.trimmingCharacters(in: .whitespaces)) else {
            mapStatus = .failure("Enter numeric latitude and longitude.")
            return
        }
        guard (-90...90).contains(lat), (-180...180).contains(lon) else {
            mapStatus = .failure("Latitude must be −90 to 90 and longitude −180 to 180.")
            return
        }
        onApplyCenter(CLLocationCoordinate2D(latitude: lat, longitude: lon))
        mapStatus = .success(String(format: "Map centered at %.6f, %.6f.", lat, lon))
    }

    private func centerOnDrone() {
        guard let coordinate = client.drone?.coordinate else {
            mapStatus = .failure("No drone location yet — wait for the drone to go live.")
            return
        }
        latText = String(format: "%.7f", coordinate.latitude)
        lonText = String(format: "%.7f", coordinate.longitude)
        onApplyCenter(coordinate)
        mapStatus = .success("Map centered on the drone's current position.")
    }
}

#Preview {
    ContentView()
}
