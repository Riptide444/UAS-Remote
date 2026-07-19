//
//  Models.swift
//  UAS4STEM Map
//
//  Shared data types for waypoints and target options.
//

import SwiftUI
import CoreLocation

/// The competition targets. Raw value is the display name and the name sent
/// to / received from the laptop server.
enum TargetOption: String, CaseIterable, Identifiable {
    case tower = "Tower"
    case unknownPickup = "Unknown Pickup"
    case unknownDropoff = "Unknown Dropoff"
    case movingTarget = "Moving Target"
    case clawHammer = "Claw Hammer"
    case ballPeenHammer = "Ball-peen Hammer"
    case dropoff = "Dropoff"

    var id: String { rawValue }
    var title: String { rawValue }

    var icon: String {
        switch self {
        case .tower: return "antenna.radiowaves.left.and.right"
        case .unknownPickup: return "shippingbox.fill"
        case .unknownDropoff, .dropoff: return "tray.and.arrow.down.fill"
        case .movingTarget: return "car.fill"
        case .clawHammer: return "hammer.fill"
        case .ballPeenHammer: return "hammer"
        }
    }

    var color: Color {
        switch self {
        case .tower: return .blue
        case .unknownPickup: return .purple
        // Same styling for the estimated and confirmed dropoff: it's one
        // physical target, told apart by the ESTIMATED/CONFIRMED badge.
        case .unknownDropoff, .dropoff: return .teal
        case .movingTarget: return .red
        case .clawHammer: return .orange
        case .ballPeenHammer: return .green
        }
    }

    /// Options offered when placing a planned (guess) pin by tapping the map.
    static let plannedChoices: [TargetOption] = [.tower, .unknownPickup, .unknownDropoff, .movingTarget]

    /// Options offered when confirming a target the drone is directly above.
    static let confirmedChoices: [TargetOption] = [.tower, .clawHammer, .ballPeenHammer, .dropoff, .movingTarget]
}

/// A waypoint as stored on the laptop server.
struct Waypoint: Identifiable, Codable, Equatable {
    enum Kind: String, Codable {
        case planned    // a guess, placed by tapping the iPad map
        case confirmed  // recorded from the drone's live position
    }

    let id: String
    let kind: Kind
    let target: String
    var lat: Double?
    var lon: Double?
    var alt: Double?
    var relativeAlt: Double?
    var heading: Double?
    var timestamp: String
    var connected: Bool?

    /// True while a locally-created pin has not been acknowledged by the server.
    var isPending: Bool = false

    enum CodingKeys: String, CodingKey {
        case id, kind, target, lat, lon, alt, heading, timestamp, connected
        case relativeAlt = "relative_alt"
    }

    var coordinate: CLLocationCoordinate2D? {
        guard let lat, let lon else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    var option: TargetOption? {
        TargetOption.allCases.first { $0.title == target }
    }

    var icon: String { option?.icon ?? "mappin" }
    var color: Color { option?.color ?? .gray }

    /// "14:03:22" out of "2026-07-15T14:03:22".
    var displayTime: String {
        if let t = timestamp.split(separator: "T").last { return String(t) }
        return timestamp
    }

    var coordinateText: String {
        guard let lat, let lon else { return "no fix" }
        return String(format: "%.7f, %.7f", lat, lon)
    }
}

/// Body sent to `POST /waypoints`.
struct WaypointCreate: Encodable {
    let id: String
    let kind: String
    let target: String
    var lat: Double?
    var lon: Double?
}

/// Live drone telemetry from `GET /status`.
struct DroneStatus: Codable {
    var lat: Double?
    var lon: Double?
    var alt: Double?
    var relativeAlt: Double?
    var heading: Double?
    /// Seconds since the server last heard a MAVLink position.
    var age: Double?
    var connected: Bool

    enum CodingKeys: String, CodingKey {
        case lat, lon, alt, heading, age, connected
        case relativeAlt = "relative_alt"
    }

    var isLive: Bool { connected && (age ?? .infinity) < 5 }

    var coordinate: CLLocationCoordinate2D? {
        guard let lat, let lon else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }
}
