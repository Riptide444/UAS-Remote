//
//  ServerClient.swift
//  UAS4STEM Map
//
//  Talks to the laptop ground-station server (Laptop Server/server.py).
//  Keeps the waypoint list in sync by polling, and queues local changes so a
//  Wi-Fi hiccup never loses a pin: planned pins placed while offline are
//  retried automatically, and deletes are retried until the server confirms.
//

import Foundation
import CoreLocation

enum ActionStatus: Equatable {
    case idle
    case info(String)
    case success(String)
    case warning(String)
    case failure(String)
}

@MainActor
final class ServerClient: ObservableObject {
    /// Merged view shown in the UI: local not-yet-synced pins + server list.
    @Published private(set) var waypoints: [Waypoint] = []
    @Published private(set) var drone: DroneStatus?
    @Published private(set) var serverReachable = false
    @Published var actionStatus: ActionStatus = .idle
    /// Target name a confirm request is in flight for (drives button spinners).
    @Published private(set) var busyTarget: String?

    /// Locally created waypoints not yet observed in a server fetch.
    private var unseenLocal: [Waypoint] = []
    /// Ids the user deleted; hidden from display until the server no longer returns them.
    private var tombstones: Set<String> = []
    /// Subset of tombstones whose DELETE request still needs to succeed.
    private var deleteQueue: Set<String> = []
    /// Last successfully fetched server list.
    private var serverWaypoints: [Waypoint] = []

    private var pollTask: Task<Void, Never>?

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 4
        cfg.timeoutIntervalForResource = 8
        return URLSession(configuration: cfg)
    }()

    private var baseURL: URL? {
        let host = (UserDefaults.standard.string(forKey: "laptopHost") ?? "")
            .trimmingCharacters(in: .whitespaces)
        let port = (UserDefaults.standard.string(forKey: "laptopPort") ?? "8765")
            .trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { return nil }
        return URL(string: "http://\(host):\(port.isEmpty ? "8765" : port)")
    }

    var isConfigured: Bool { baseURL != nil }

    // MARK: - Lifecycle

    func start() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    // MARK: - User actions

    /// Drop a planned (guess) pin at a tapped map coordinate and sync it.
    func addPlanned(_ target: TargetOption, at coordinate: CLLocationCoordinate2D) {
        var wp = Waypoint(
            id: UUID().uuidString,
            kind: .planned,
            target: target.title,
            lat: coordinate.latitude,
            lon: coordinate.longitude,
            timestamp: Self.localTimestamp()
        )
        wp.isPending = true
        unseenLocal.insert(wp, at: 0)
        rebuildDisplay()

        guard let base = baseURL else {
            actionStatus = .warning("Pin saved on iPad — set the laptop's IP in Settings to sync")
            return
        }
        actionStatus = .info("Placing planned \(target.title)…")
        Task {
            if let saved = await self.postWaypoint(
                WaypointCreate(id: wp.id, kind: "planned", target: wp.target, lat: wp.lat, lon: wp.lon),
                base: base
            ) {
                self.markSynced(saved)
                self.actionStatus = .success("Planned \(target.title) synced to server")
            } else {
                self.actionStatus = .warning("Server unreachable — pin saved on iPad, will retry")
            }
        }
    }

    /// Record a confirmed target at the drone's current position (server-side).
    func confirmOverhead(_ target: TargetOption) {
        guard let base = baseURL else {
            actionStatus = .failure("Set the laptop's IP in Settings first")
            return
        }
        guard busyTarget == nil else { return }
        busyTarget = target.title
        actionStatus = .info("Confirming \(target.title) at drone position…")
        Task {
            let body = WaypointCreate(id: UUID().uuidString, kind: "confirmed", target: target.title)
            if let saved = await self.postWaypoint(body, base: base) {
                self.unseenLocal.insert(saved, at: 0)
                self.rebuildDisplay()
                if saved.lat == nil {
                    self.actionStatus = .warning("\(target.title) recorded, but the server has no drone fix")
                } else {
                    self.actionStatus = .success("\(target.title) confirmed at \(saved.coordinateText)")
                }
            } else {
                self.actionStatus = .failure("Server unreachable — \(target.title) was NOT recorded")
            }
            self.busyTarget = nil
        }
    }

    /// Delete a waypoint locally and on the server (retried until it sticks).
    func delete(_ waypoint: Waypoint) {
        unseenLocal.removeAll { $0.id == waypoint.id }
        tombstones.insert(waypoint.id)
        deleteQueue.insert(waypoint.id)
        rebuildDisplay()

        guard let base = baseURL else { return }
        Task {
            if await self.sendDelete(id: waypoint.id, base: base) {
                self.deleteQueue.remove(waypoint.id)
                self.serverWaypoints.removeAll { $0.id == waypoint.id }
                self.actionStatus = .success("Deleted \(waypoint.target)")
            } else {
                self.actionStatus = .warning("Server unreachable — delete will retry")
            }
        }
    }

    // MARK: - Polling

    private func tick() async {
        guard let base = baseURL else {
            serverReachable = false
            drone = nil
            return
        }

        // Retry queued deletes first so the fetch below reflects them.
        for id in Array(deleteQueue) {
            if await sendDelete(id: id, base: base) {
                deleteQueue.remove(id)
            }
        }

        // Retry planned pins that never reached the server.
        for wp in unseenLocal where wp.isPending {
            let body = WaypointCreate(id: wp.id, kind: wp.kind.rawValue, target: wp.target, lat: wp.lat, lon: wp.lon)
            if let saved = await postWaypoint(body, base: base) {
                markSynced(saved)
            }
        }

        // Fetch the authoritative list.
        do {
            let (data, response) = try await session.data(from: base.appendingPathComponent("waypoints"))
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            let fetched = try JSONDecoder().decode([Waypoint].self, from: data)
            let fetchedIDs = Set(fetched.map(\.id))
            serverWaypoints = fetched
            unseenLocal.removeAll { fetchedIDs.contains($0.id) && !tombstones.contains($0.id) }
            tombstones.formIntersection(fetchedIDs)  // done hiding ones the server dropped
            serverReachable = true
            rebuildDisplay()
        } catch {
            serverReachable = false
        }

        // Live drone telemetry (best effort).
        if serverReachable {
            drone = try? await fetchStatus(base: base)
        } else {
            drone = nil
        }
    }

    private func rebuildDisplay() {
        let serverIDs = Set(serverWaypoints.map(\.id))
        let local = unseenLocal.filter { !serverIDs.contains($0.id) && !tombstones.contains($0.id) }
        let remote = serverWaypoints.filter { !tombstones.contains($0.id) }
        waypoints = local + remote
    }

    private func markSynced(_ saved: Waypoint) {
        if let idx = unseenLocal.firstIndex(where: { $0.id == saved.id }) {
            unseenLocal[idx] = saved
        }
        rebuildDisplay()
    }

    // MARK: - Requests

    private func postWaypoint(_ body: WaypointCreate, base: URL) async -> Waypoint? {
        var request = URLRequest(url: base.appendingPathComponent("waypoints"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(body)
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            struct Reply: Decodable { let waypoint: Waypoint }
            return try JSONDecoder().decode(Reply.self, from: data).waypoint
        } catch {
            return nil
        }
    }

    /// Returns true when the waypoint is gone from the server (2xx or 404).
    private func sendDelete(id: String, base: URL) async -> Bool {
        var request = URLRequest(url: base.appendingPathComponent("waypoints/\(id)"))
        request.httpMethod = "DELETE"
        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return false }
            return (200..<300).contains(http.statusCode) || http.statusCode == 404
        } catch {
            return false
        }
    }

    private func fetchStatus(base: URL) async throws -> DroneStatus {
        let (data, response) = try await session.data(from: base.appendingPathComponent("status"))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(DroneStatus.self, from: data)
    }

    private static func localTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter.string(from: Date())
    }
}
